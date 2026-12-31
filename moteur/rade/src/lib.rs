// SPDX-License-Identifier: GPL-3.0-only
//! Le FM-1 émulé tourne sur son propre fil, un peu en avance sur le son ; l'app lui parle par une file.
use fm1_soc::{machine::*, Action};
use std::cell::UnsafeCell;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering::*};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

const RATE: u64 = 44_100;
const RING: usize = 1 << 13;
const FIRST: usize = 384; // la réserve de départ, en plus d'un bloc de la carte son ; elle grandit si la machine ne suit pas
const EARLY: usize = 1536; // au début, plus : traduire du code neuf prend du temps ; elle redescend ensuite
const STEP: usize = 256;
const MOST: usize = 4096;
const REC_MAX: usize = 2 * 44_100 * 20;
const HOLD_MS: u64 = 24; // un contact dure au moins ça : une image d'écran, plusieurs lectures du clavier

enum Cmd {
    Load { id: u32, pkg: Vec<u8>, saved: Vec<u8> },
    Key { id: u8, down: bool },
    Enc { enc: u8, clicks: i32 },
    Pot(u16),
    Midi { packet: u32, time: u64 },
    Sync(Sender<()>),
}

/// Un seul fil écrit (l'émulation), un seul lit (le son).
struct Ring {
    data: UnsafeCell<[[f32; 2]; RING]>,
    w: AtomicUsize,
    r: AtomicUsize,
}
unsafe impl Sync for Ring {}
impl Ring {
    fn fill(&self) -> usize {
        self.w.load(Acquire).wrapping_sub(self.r.load(Acquire))
    }
    fn push(&self, v: [f32; 2]) -> bool {
        let w = self.w.load(Relaxed);
        if w.wrapping_sub(self.r.load(Acquire)) >= RING {
            return false;
        }
        unsafe { (*self.data.get())[w % RING] = v };
        self.w.store(w.wrapping_add(1), Release);
        true
    }
}
static RINGS: Ring = Ring { data: UnsafeCell::new([[0.0; 2]; RING]), w: AtomicUsize::new(0), r: AtomicUsize::new(0) };
static TARGET: AtomicUsize = AtomicUsize::new(EARLY);
static NEED: AtomicUsize = AtomicUsize::new(FIRST);
static FLOWING: AtomicBool = AtomicBool::new(false); // le firmware envoie du son en ce moment
static SKIP: AtomicBool = AtomicBool::new(false); // le son vide la réserve : une autre machine arrive
static DROPS: AtomicU32 = AtomicU32::new(0);
static HEARD: AtomicU64 = AtomicU64::new(0); // échantillons joués avant le dernier bloc, et l'heure de ce bloc
static HEARD_AT: AtomicU64 = AtomicU64::new(0);
static BEAT: AtomicU32 = AtomicU32::new(0); // impair pendant que le son écrit ces trois-là : on relit
static BLOCK: AtomicU64 = AtomicU64::new(0); // la taille d'un bloc, et l'avance avec laquelle la carte son le demande
static LEAD: AtomicU64 = AtomicU64::new(0);
static MIDI_SEEN: AtomicU32 = AtomicU32::new(0);

#[derive(Default)]
struct Record {
    on: bool,
    armed: bool,
    done: u32,
    lost: u32,
    data: Vec<f32>,
}
struct Shared {
    state: State,
    message: String,
    screen: Vec<u16>,
    peaks: [f32; 2],
    flash: Vec<(u32, Vec<u8>)>,
    rec: Record,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct State {
    light: [u8; 41],
    load: u32,
    phase: u32,
    frame: u32,
    midi_seen: u32,
    dropouts: u32,
    delay: u32,
    speed: f32,
}
static SHARED: OnceLock<Mutex<Shared>> = OnceLock::new();
static SEND: OnceLock<Mutex<Sender<Cmd>>> = OnceLock::new();
static LOADS: AtomicU32 = AtomicU32::new(0);
static TICKETS: AtomicU32 = AtomicU32::new(0);

fn shared() -> MutexGuard<'static, Shared> {
    SHARED
        .get_or_init(|| {
            Mutex::new(Shared {
                state: State { light: [0; 41], load: 0, phase: 0, frame: 0, midi_seen: 0, dropouts: 0, delay: 0, speed: 0.0 },
                message: String::new(),
                screen: vec![0; 240 * 240],
                peaks: [0.0; 2],
                flash: vec![],
                rec: Record::default(),
            })
        })
        .lock()
        .unwrap_or_else(|e| e.into_inner())
}
fn send(c: Cmd) {
    if let Some(s) = SEND.get() {
        let _ = s.lock().unwrap_or_else(|e| e.into_inner()).send(c);
    }
}

#[repr(C)]
struct Timebase {
    numer: u32,
    denom: u32,
}
extern "C" {
    fn mach_absolute_time() -> u64;
    fn mach_timebase_info(t: *mut Timebase) -> i32;
    fn pthread_set_qos_class_self_np(class: u32, priority: i32) -> i32;
}
/// Tops de l'horloge du Mac par seconde.
fn ticks() -> f64 {
    static T: OnceLock<f64> = OnceLock::new();
    *T.get_or_init(|| {
        let mut t = Timebase { numer: 1, denom: 1 };
        unsafe { mach_timebase_info(&mut t) };
        1e9 * t.denom as f64 / t.numer as f64
    })
}

/// Une machine allumée.
struct Ship {
    id: u32,
    m: Machine,
    made: u64,       // échantillons sortis
    audio_ms: u64,   // date de la machine au dernier son
    wall: Option<(Instant, u64)>, // sans son, c'est l'heure du Mac qui la retient
    changed: [u64; 41],
    last_midi: u64,
    flash: Vec<(u32, Vec<u8>)>,
    flash_ms: u64,
    shown_ms: u64,
    revision: u32,
    busy: Duration,
    busy_ms: u64,
}

impl Ship {
    fn new(id: u32, pkg: &[u8], saved: &[u8]) -> Result<Ship, String> {
        let st = fm1_soc::stock_from_package(pkg, None)?;
        if st.board != fm1_soc::Board::Fm1 {
            return Err("ce firmware est fait pour un autre appareil que le FM-1".into());
        }
        let o = Options { jit: true, sfc: true, ..Default::default() };
        let mut m = Machine::from_stock(st, &o);
        if saved.len() % (4 + SECTOR) != 0 {
            return Err("sa mémoire gardée est abîmée".into());
        }
        let sectors: Vec<(u32, &[u8])> = saved.chunks(4 + SECTOR).map(|c| (u32::from_le_bytes([c[0], c[1], c[2], c[3]]), &c[4..])).collect();
        m.restore_sectors(&sectors).map_err(|e| format!("sa mémoire gardée est abîmée ({e})"))?;
        let flash = m.changed_sectors();
        Ok(Ship { id, m, made: 0, audio_ms: 0, wall: None, changed: [0; 41], last_midi: 0, flash, flash_ms: 0, shown_ms: 0, revision: u32::MAX, busy: Duration::ZERO, busy_ms: 0 })
    }
    fn at(&mut self, at: u64, a: Action) {
        let s = &mut self.m.soc.periph.script;
        let k = s.partition_point(|(t, _)| *t <= at);
        s.insert(k, (at, a));
    }
    fn hz(&self) -> u64 {
        self.m.soc.periph.hz
    }
    fn now(&self) -> u64 {
        self.m.soc.periph.cycles
    }
    fn key(&mut self, id: u8, down: bool) {
        let at = self.now().max(self.changed[id as usize] + HOLD_MS * self.hz() / 1000);
        self.changed[id as usize] = at;
        self.at(at, Action::Key { id, down });
    }
    /// Un message garde sa place dans le temps : le même retard pour tous, juste assez pour n'arriver jamais trop tard.
    fn midi(&mut self, packet: u32, time: u64) {
        let mut at = self.now();
        let (mut heard, mut heard_at) = (0, 0);
        for _ in 0..100 {
            let b = BEAT.load(Acquire);
            (heard, heard_at) = (HEARD.load(Acquire), HEARD_AT.load(Acquire));
            if b & 1 == 0 && BEAT.load(Acquire) == b {
                break;
            }
            std::hint::spin_loop();
        }
        if FLOWING.load(Relaxed) && heard_at != 0 && time != 0 {
            let since = (time as i64).wrapping_sub(heard_at as i64) as f64 / ticks() * RATE as f64;
            let want = heard as f64 + since + (TARGET.load(Relaxed) as u64 + BLOCK.load(Relaxed) + LEAD.load(Relaxed)) as f64;
            let ahead = want - self.made as f64;
            if ahead > 0.0 && ahead < 2.0 * MOST as f64 {
                at += (ahead * self.hz() as f64 / RATE as f64) as u64;
            }
        }
        at = at.max(self.last_midi);
        self.last_midi = at;
        let st = (packet >> 8) as u8;
        let n = match st {
            0xF8..=0xFF => 1,
            0xC0..=0xDF => 2,
            0x80..=0xEF => 3,
            _ => return,
        };
        for b in [st, (packet >> 16) as u8 & 127, (packet >> 24) as u8 & 127].into_iter().take(n) {
            self.at(at, Action::Midi { b });
        }
    }
    fn encoded(&self) -> Vec<u8> {
        self.flash.iter().flat_map(|(at, d)| at.to_le_bytes().into_iter().chain(d.iter().copied())).collect()
    }
    fn look_at_flash(&mut self) {
        let now = self.m.changed_sectors();
        if now != self.flash {
            self.flash = now;
            let e = (self.id, self.encoded());
            let mut s = shared();
            s.flash.retain(|f| f.0 != self.id);
            s.flash.push(e);
        }
    }
    fn publish(&mut self) {
        let ms = self.m.soc.periph.ms();
        let leds = self.m.soc.periph.led_shown();
        let mut s = shared();
        for (i, v) in leds.iter().enumerate() {
            // une LED allumée ne l'est qu'un onzième du temps ; l'œil voit à peu près la racine.
            // l'ordre du circuit : OCT-, OCT+, FX… REC ; celui de la façade : FX… REC, OCT-, OCT+
            let k = if i < 2 { i + 12 } else if i < 14 { i - 2 } else { i };
            s.state.light[k] = ((v / 0.08).clamp(0.0, 1.0).sqrt() * 255.0) as u8;
        }
        if self.revision != self.m.soc.lcd.revision {
            self.revision = self.m.soc.lcd.revision;
            s.screen.copy_from_slice(&self.m.soc.lcd.fb);
            s.state.frame = s.state.frame.wrapping_add(1);
        }
        s.state.phase = if self.made > 0 || ms > 3000 { 2 } else { 1 };
        if ms >= self.busy_ms + 500 {
            s.state.speed = (ms - self.busy_ms) as f32 / 1000.0 / self.busy.as_secs_f32().max(1e-6);
            self.busy_ms = ms;
            self.busy = Duration::ZERO;
        }
    }
    /// Avance d'un petit pas, si le moment est venu. Faux : il n'y a rien à faire tout de suite.
    fn step(&mut self) -> Result<bool, String> {
        let ms = self.m.soc.periph.ms();
        let flowing = self.made > 0 && ms < self.audio_ms + 60;
        FLOWING.store(flowing, Relaxed);
        if flowing {
            self.wall = None;
            if RINGS.fill() >= TARGET.load(Relaxed) {
                return Ok(false);
            }
        } else {
            let (t, from) = *self.wall.get_or_insert((Instant::now(), ms));
            if ms > from + t.elapsed().as_millis() as u64 {
                return Ok(false);
            }
        }
        let t = Instant::now();
        let until = self.now() + self.hz() / 2000;
        while self.now() < until {
            self.m.run(10_000)?;
        }
        self.busy += t.elapsed();
        self.take_sound();
        let ms = self.m.soc.periph.ms();
        if ms >= self.shown_ms + 15 {
            self.shown_ms = ms;
            self.publish();
        }
        if ms >= self.flash_ms + 500 {
            self.flash_ms = ms;
            self.look_at_flash();
            // tant que rien n'a manqué, la réserve de départ fond, 3 ms par seconde
            let (t, need) = (TARGET.load(Relaxed), NEED.load(Relaxed));
            if ms > 8000 && t > need && DROPS.load(Relaxed) == 0 {
                let _ = TARGET.compare_exchange(t, (t - 64).max(need), Relaxed, Relaxed);
            }
        }
        Ok(true)
    }
    fn take_sound(&mut self) {
        let p = &mut self.m.soc.periph;
        if p.audio.len() < 2 {
            return;
        }
        self.audio_ms = p.ms();
        let mut s = shared();
        let (mut pl, mut pr) = (0f32, 0f32);
        let n = p.audio.len() / 2;
        for f in p.audio[..2 * n].chunks(2) {
            let v = [f[0] as f32 / 32768.0, f[1] as f32 / 32768.0];
            RINGS.push(v);
            pl = pl.max(v[0].abs());
            pr = pr.max(v[1].abs());
            if s.rec.armed && (f[0].unsigned_abs() > 3 || f[1].unsigned_abs() > 3) {
                s.rec.armed = false;
                s.rec.on = true;
            }
            if s.rec.on {
                if s.rec.data.len() < REC_MAX { s.rec.data.extend(v) } else { s.rec.lost += 1 }
            }
        }
        s.peaks[0] = s.peaks[0].max(pl);
        s.peaks[1] = s.peaks[1].max(pr);
        self.made += n as u64;
        p.audio.drain(..2 * n);
    }
}

fn why(e: Box<dyn std::any::Any + Send>) -> String {
    let s = e.downcast_ref::<String>().cloned().or_else(|| e.downcast_ref::<&str>().map(|s| s.to_string()));
    format!("l'émulateur a calé : {}", s.unwrap_or_default())
}

fn sail(rx: Receiver<Cmd>) {
    unsafe { pthread_set_qos_class_self_np(0x21, 0) };
    let mut ship: Option<Ship> = None;
    let mut pot = 800u16;
    loop {
        // sans machine, ou machine en avance : on attend un geste, pas plus d'une milliseconde
        let mut next = rx.try_recv().ok();
        while let Some(c) = next {
            match c {
                Cmd::Load { id, pkg, saved } => {
                    if let Some(s) = ship.as_mut() {
                        s.look_at_flash();
                    }
                    ship = None;
                    FLOWING.store(false, Relaxed);
                    SKIP.store(true, Release);
                    TARGET.store(EARLY, Relaxed);
                    DROPS.store(0, Relaxed);
                    let built = catch_unwind(AssertUnwindSafe(|| Ship::new(id, &pkg, &saved))).unwrap_or_else(|e| Err(why(e)));
                    let mut s = shared();
                    s.state = State { light: [0; 41], load: id, phase: 1, speed: 0.0, frame: s.state.frame.wrapping_add(1), ..s.state };
                    s.screen.fill(0);
                    s.message.clear();
                    match built {
                        Ok(mut b) => {
                            b.at(0, Action::Adc { ch: 4, value: pot });
                            // l'anneau contient peut-être encore l'ancienne machine : elle compte comme déjà sortie
                            b.made = 0;
                            ship = Some(b);
                        }
                        Err(e) => {
                            s.state.phase = 3;
                            s.message = e;
                        }
                    }
                }
                Cmd::Sync(back) => {
                    if let Some(s) = ship.as_mut() {
                        s.look_at_flash();
                    }
                    let _ = back.send(());
                }
                Cmd::Pot(v) => {
                    pot = v;
                    if let Some(s) = ship.as_mut() {
                        let now = s.now();
                        s.at(now, Action::Adc { ch: 4, value: v });
                    }
                }
                Cmd::Key { id, down } => {
                    if let Some(s) = ship.as_mut() {
                        s.key(id, down);
                    }
                }
                Cmd::Enc { enc, clicks } => {
                    if let Some(s) = ship.as_mut() {
                        let now = s.now();
                        s.at(now, Action::Enc { enc, clicks });
                    }
                }
                Cmd::Midi { packet, time } => {
                    if let Some(s) = ship.as_mut() {
                        s.midi(packet, time);
                    }
                }
            }
            next = rx.try_recv().ok();
        }
        let ran = match ship.as_mut() {
            Some(s) => catch_unwind(AssertUnwindSafe(|| s.step())).unwrap_or_else(|e| Err(why(e))),
            None => Ok(false),
        };
        match ran {
            Ok(true) => {}
            Ok(false) => std::thread::sleep(Duration::from_micros(if ship.is_some() { 700 } else { 5000 })),
            Err(e) => {
                FLOWING.store(false, Relaxed);
                if let Some(s) = ship.as_mut() {
                    let _ = catch_unwind(AssertUnwindSafe(|| { s.publish(); s.look_at_flash() }));
                }
                ship = None;
                let mut s = shared();
                s.state.phase = 3;
                s.message = e;
            }
        }
    }
}

// ---- l'interface C (Sources/CRade/include/CRade.h)

#[no_mangle]
pub extern "C" fn rd_start() {
    SEND.get_or_init(|| {
        let (tx, rx) = channel();
        std::thread::Builder::new().name("rade.fm1".into()).stack_size(8 << 20).spawn(move || sail(rx)).expect("le fil de la machine");
        Mutex::new(tx)
    });
}
unsafe fn bytes(p: *const u8, n: u32) -> Vec<u8> {
    if p.is_null() || n == 0 { vec![] } else { std::slice::from_raw_parts(p, n as usize).to_vec() }
}
/// # Safety
/// Les deux tampons ont la taille dite.
#[no_mangle]
pub unsafe extern "C" fn rd_load(p: *const u8, n: u32, saved: *const u8, sn: u32) -> u32 {
    let id = LOADS.fetch_add(1, Relaxed) + 1;
    send(Cmd::Load { id, pkg: bytes(p, n), saved: bytes(saved, sn) });
    id
}
#[no_mangle]
pub extern "C" fn rd_button(b: u32, down: bool) {
    if b < 14 {
        send(Cmd::Key { id: if b < 12 { b + 2 } else { b - 12 } as u8, down });
    }
}
#[no_mangle]
pub extern "C" fn rd_key(k: u32, down: bool) {
    if k < 27 {
        send(Cmd::Key { id: 14 + k as u8, down });
    }
}
#[no_mangle]
pub extern "C" fn rd_encoder(e: u32, clicks: i32) {
    if e < 7 && clicks != 0 {
        send(Cmd::Enc { enc: [0, 1, 6, 2, 3, 4, 5][e as usize], clicks });
    }
}
#[no_mangle]
pub extern "C" fn rd_master(v: u32) {
    send(Cmd::Pot(v.min(1023) as u16));
}
#[no_mangle]
pub extern "C" fn rd_midi(packet: u32, time: u64) {
    if packet & 15 != 15 {
        MIDI_SEEN.fetch_add(1, Relaxed);
    }
    send(Cmd::Midi { packet, time });
}
/// # Safety
/// `left` (et `right`, s'il est donné) ont `frames` places.
#[no_mangle]
pub unsafe extern "C" fn rd_render(left: *mut f32, right: *mut f32, frames: u32, host_time: u64) {
    let w = RINGS.w.load(Acquire);
    let mut r = RINGS.r.load(Relaxed);
    if SKIP.swap(false, AcqRel) {
        r = w;
        HEARD.store(0, Release);
        BLOCK.store(0, Relaxed);
    }
    let before = HEARD.load(Relaxed);
    let last = BLOCK.load(Relaxed);
    let have = w.wrapping_sub(r).min(frames as usize);
    for i in 0..frames as usize {
        let v = if i < have { (*RINGS.data.get())[r.wrapping_add(i) % RING] } else { [0.0; 2] };
        *left.add(i) = v[0];
        if !right.is_null() {
            *right.add(i) = v[1];
        }
    }
    RINGS.r.store(r.wrapping_add(have), Release);
    let need = (frames as usize + FIRST).min(MOST);
    NEED.store(need, Relaxed);
    if TARGET.load(Relaxed) < need {
        TARGET.store(need, Relaxed);
    } else if have < frames as usize && FLOWING.load(Relaxed) && before + last > RATE / 2 {
        // elle n'a pas suivi : on prend plus d'avance, et on ne revient pas en arrière
        DROPS.fetch_add(1, Relaxed);
        TARGET.store((TARGET.load(Relaxed) + STEP).min(MOST), Relaxed);
    }
    let lead = (host_time as i64).wrapping_sub(mach_absolute_time() as i64) as f64 / ticks() * RATE as f64;
    LEAD.store(if host_time == 0 { 0 } else { lead.clamp(0.0, 4096.0) as u64 }, Relaxed);
    // `have` échantillons partent à cette heure : le compte d'avant ce bloc
    BEAT.fetch_add(1, AcqRel);
    HEARD.store(before + last, Release);
    BLOCK.store(have as u64, Relaxed);
    HEARD_AT.store(host_time, Release);
    BEAT.fetch_add(1, AcqRel);
}
#[no_mangle]
pub extern "C" fn rd_state() -> State {
    let mut s = shared().state;
    s.midi_seen = MIDI_SEEN.load(Relaxed);
    s.dropouts = DROPS.load(Relaxed);
    s.delay = TARGET.load(Relaxed) as u32;
    s
}
/// # Safety
/// `out` a `size` octets.
#[no_mangle]
pub unsafe extern "C" fn rd_message(out: *mut u8, size: u32) {
    let s = shared();
    let mut n = s.message.len().min(size.saturating_sub(1) as usize);
    while !s.message.is_char_boundary(n) {
        n -= 1;
    }
    std::ptr::copy_nonoverlapping(s.message.as_ptr(), out, n);
    *out.add(n) = 0;
}
/// # Safety
/// `out` a 240 × 240 places.
#[no_mangle]
pub unsafe extern "C" fn rd_screen(out: *mut u16) {
    let s = shared();
    std::ptr::copy_nonoverlapping(s.screen.as_ptr(), out, s.screen.len());
}
/// # Safety
/// Les deux adresses sont valables.
#[no_mangle]
pub unsafe extern "C" fn rd_take_peaks(l: *mut f32, r: *mut f32) {
    let p = std::mem::take(&mut shared().peaks);
    *l = p[0];
    *r = p[1];
}
/// # Safety
/// `out` a RD_FLASH_MAX octets.
#[no_mangle]
pub unsafe extern "C" fn rd_take_flash(out: *mut u8, load: *mut u32) -> u32 {
    let mut s = shared();
    if s.flash.is_empty() {
        return 0;
    }
    let (id, d) = s.flash.remove(0);
    *load = id;
    std::ptr::copy_nonoverlapping(d.as_ptr(), out, d.len());
    d.len() as u32
}
#[no_mangle]
pub extern "C" fn rd_sync() -> bool {
    let (tx, rx) = channel();
    send(Cmd::Sync(tx));
    rx.recv_timeout(Duration::from_secs(2)).is_ok()
}
#[no_mangle]
pub extern "C" fn rd_record(on: bool) -> u32 {
    let mut s = shared();
    let t = TICKETS.fetch_add(1, Relaxed) + 1;
    if on {
        s.rec = Record { armed: true, ..Default::default() };
    } else {
        s.rec.on = false;
        s.rec.armed = false;
    }
    s.rec.done = t;
    t
}
#[no_mangle]
pub extern "C" fn rd_record_done() -> u32 {
    shared().rec.done
}
#[no_mangle]
pub extern "C" fn rd_record_ready() -> u32 {
    (shared().rec.data.len() / 2) as u32
}
#[no_mangle]
pub extern "C" fn rd_record_lost() -> u32 {
    shared().rec.lost
}
/// # Safety
/// `out` a 2 × `frames` places.
#[no_mangle]
pub unsafe extern "C" fn rd_record_read(out: *mut f32, frames: u32) -> u32 {
    let mut s = shared();
    let n = (s.rec.data.len() / 2).min(frames as usize);
    std::ptr::copy_nonoverlapping(s.rec.data.as_ptr(), out, 2 * n);
    s.rec.data.drain(..2 * n);
    n as u32
}
