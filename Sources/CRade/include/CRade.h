/* SPDX-License-Identifier: GPL-3.0-only */
/* Rade : ce que l'app voit du FM-1 émulé (moteur/rade). Tout s'appelle de n'importe quel fil ;
 * rd_render est fait pour le fil audio : il n'attend rien et n'alloue rien. */
#ifndef CRADE_H
#define CRADE_H
#include <stdbool.h>
#include <stdint.h>

#define RD_LCD 240
#define RD_FLASH_MAX 1049600u           /* 256 secteurs : 4 octets d'adresse et 4096 de contenu chacun */

/* les boutons dans l'ordre de la façade */
enum { RB_FX, RB_SEL, RB_ENV, RB_LFO, RB_EDIT, RB_GLO, RB_HOME, RB_SAVE, RB_ARP, RB_SEQ, RB_PLAY, RB_REC, RB_OCTDN, RB_OCTUP };
enum { RE_SELECT, RE_ALGO, RE_PRESET, RE_K1, RE_K2, RE_K3, RE_K4 };
enum { RP_EMPTY, RP_BOOT, RP_RUN, RP_HALT };

typedef struct {
    uint8_t light[41];                  /* 14 boutons puis 27 touches, 0 à 255 */
    uint32_t load;                      /* le numéro du chargement en cours */
    uint32_t phase;                     /* RP_* */
    uint32_t frame;                     /* change quand l'écran change */
    uint32_t midi_seen;
    uint32_t dropouts;                  /* fois où le son a manqué depuis le chargement */
    uint32_t delay;                     /* la réserve de son, en échantillons */
    float speed;                        /* vitesse possible, en fois le temps réel */
} rd_state_t;

void rd_start(void);
/* Allume la machine avec ce paquet .fwsc et la mémoire gardée (secteurs, ou rien). Rend le numéro du chargement. */
uint32_t rd_load(const uint8_t *package, uint32_t size, const uint8_t *sectors, uint32_t sectors_size);
void rd_button(uint32_t b, bool down);
void rd_key(uint32_t k, bool down);
void rd_encoder(uint32_t e, int32_t steps);
void rd_master(uint32_t v);             /* 0 à 1023 */
void rd_midi(uint32_t packet, uint64_t host_time);      /* paquet USB-MIDI */

void rd_render(float *left, float *right, uint32_t frames, uint64_t host_time);
rd_state_t rd_state(void);
void rd_message(char *out, uint32_t size);              /* pourquoi elle s'est arrêtée */
void rd_screen(uint16_t *rgb565);
void rd_take_peaks(float *left, float *right);

/* La mémoire : les secteurs que le firmware a écrits. Rend la taille (0 : rien de neuf) et le chargement concerné. */
uint32_t rd_take_flash(uint8_t *out, uint32_t *load);
/* Fait relever la mémoire tout de suite ; faux si le moteur ne répond pas. */
bool rd_sync(void);

/* La prise : elle commence au premier son. */
uint32_t rd_record(bool on);
uint32_t rd_record_done(void);
uint32_t rd_record_ready(void);
uint32_t rd_record_read(float *stereo, uint32_t frames);
uint32_t rd_record_lost(void);
#endif
