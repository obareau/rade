# Rade

Tous les firmwares du FM-1 dans une app Mac. Le catalogue de [The Firmware Hub](https://thefirmwarehub.com) est à gauche, la machine à droite : un clic télécharge un firmware chez son auteur et le lance.

Rade n'est pas une adaptation d'un firmware, comme [Hortator](https://github.com/obareau/hortator-mac) ou [Tartane](https://github.com/obareau/tartane) : c'est un FM-1 émulé, qui exécute les vrais paquets `.fwsc` sans les modifier. L'émulateur est [fm1-emu](https://github.com/joakimeriksson/fm1-emu), de Joakim Eriksson.

![Rade](docs/rade.png)

App non officielle, sans lien avec M-VAVE ni avec le Hub. macOS 12.3 ou plus récent, puce Apple ou Intel. Testée sur les deux, sur de vrais Mac ; sur Intel, les firmwares les plus gourmands peuvent craquer.

## Installer

Télécharger le zip de la [dernière version](https://github.com/obareau/rade/releases/latest) et glisser **Rade.app** dans Applications.

L'app n'est pas notarisée par Apple : macOS bloque la première ouverture. L'ouvrir une fois, puis Réglages Système → Confidentialité et sécurité → **Ouvrir quand même**. Sous macOS 12 à 14, clic droit → **Ouvrir** suffit.

## Choisir un firmware

- **Clic** : le télécharger s'il n'est pas à bord (flèche vers le bas), puis l'allumer. Une étiquette claire est à bord, l'orange est celle qui joue.
- **Flèche oblique** : celui-là (27 sur 685) n'est pas publié sur GitHub sous une forme que Rade sait prendre. Le clic ouvre la page de l'auteur ; glisse ensuite le `.fwsc` sur la fenêtre.
- **Glisser un `.fwsc`** n'importe où sur la fenêtre, ou ⌘O : pour tes propres firmwares.
- **⌘F** cherche dans les noms, les auteurs et les descriptions. Les descriptions sont celles des auteurs, en anglais.
- **Clic droit** : page de l'auteur, mise à jour, effacer sa mémoire, retirer du bord.
- Le firmware d'usine V15 de M-VAVE est dans la liste. Ses sons d'usine ne sont pas dans son paquet : il démarre avec une petite banque de l'émulateur.

La fiche en bas dit si l'auteur de fm1-emu a déjà vu ce firmware tourner (521 du Hub).

## Jouer

| | |
|---|---|
| deux rangées de lettres | les 27 touches (⌘K montre les repères) |
| Espace | PLAY |
| molette, ou glisser | tourner un bouton |
| clic droit sur une touche ou un bouton | le garder enfoncé, pour les combinaisons |
| ⌘R | enregistrer une prise |
| ⇧⌘R | éteindre et rallumer |

Ce que fait chaque bouton dépend du firmware : ⌘? ouvre sa page. Le MIDI reçu va à la prise MIDI IN de la machine ; les canaux dépendent aussi du firmware.

Dans la fente, le pourcentage est la part d'un cœur du Mac que prend l'émulation. Au-delà de 100 %, le firmware est trop lourd et le son craque. C'est surtout le cas sur un Mac Intel, avec des firmwares comme Melodee ou CoralFlower ; Hortator et Felucca sont plus légers.

## Les mémoires

Chaque firmware garde ses presets, ses projets et ses réglages, comme sur la machine, dans `~/Library/Application Support/Rade/memoires`. **Chaque version a sa propre mémoire** : après une mise à jour, la nouvelle repart de zéro, et l'ancienne reste sur le disque.

Il faut enregistrer avec le firmware lui-même (souvent SAVE) : ce qui n'est pas enregistré est perdu quand on change de firmware, comme quand on éteint le FM-1.

## Les prises

WAV 24 bits, 44,1 kHz, stéréo, dans `~/Music/Rade`. La prise attend le premier son. C'est la sortie de la machine, au bit près ; pas de pistes séparées, puisque chaque firmware mélange les siennes à l'intérieur.

## Ce qui ne marche pas

- Pas de sortie MIDI, pas de Bluetooth, pas de port USB : les éditeurs web et l'envoi de fichiers ne voient pas cette machine.
- Trois firmwares connus : VIBE FM Link plante, Drumtonic reste muet, LSDJBurrito attend un morceau par USB.
- La fidélité au vrai FM-1 est celle de fm1-emu. Je ne l'ai pas comparée à une vraie machine.
- À la première utilisation d'une fonction, l'émulateur traduit son code : un petit trou de son est possible. La réserve de son est plus longue au démarrage pour cette raison, puis descend à environ 15 ms.

## Internet

Rade lit la liste du Hub une fois par jour au plus, et télécharge les paquets chez leurs auteurs, sur GitHub. Un paquet dont l'empreinte SHA-256 n'est pas celle que le Hub a vérifiée est refusé. Rien d'autre ne sort du Mac.

## Construire

Command Line Tools d'Apple et Rust 1.89 ou plus récent, avec ses deux cibles :

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
bash build_app.sh --install
```

Vérifier, sans fenêtre ni son, avec un dossier contenant Hortator 1.0.1 et le V15 en `.fwsc` :

```bash
build/Rade.app/Contents/MacOS/Rade --selftest DOSSIER
```

## Licences

Rade est sous GPL v3 (`LICENSE`). `moteur/fm1-*` vient de fm1-emu, sous licence MIT (`moteur/LICENSE-fm1-emu`, `moteur/ORIGINE.txt`).

Firmware list: The Firmware Hub – <https://thefirmwarehub.com>, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), réduite à une partie de ses champs dans `ressources/catalogue.json`. Les textes des fiches et les firmwares appartiennent à leurs auteurs, chacun sous sa licence ; Rade n'en contient aucun.
