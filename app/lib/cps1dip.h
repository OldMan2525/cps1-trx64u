// Default DIP switch bytes of the CPS-1 sets, keyed by the MAME set name (the .rom file's name without the extension) or by the start of the MRA's game name.
// Source: the <switches default="A,B,C[,D]"> attribute of jotego's MRA files (github.com/jotego/jtbin, folder mra, only that attribute and the set / game names: no ROM data),
// as of 2026-12-21. The first byte is dipsw[7:0] (bank A), the second [15:8] (B), the third [23:16] (C): Gulun.Pa! (ff,ff,df,ff) puts "Demo Sounds" (bit 21 = C bit 5) there.
// The fourth byte some MRAs give (dipsw[31:24]: PCB type bit 24, service bit 30) is not part of the table: "PCB type" is a setting of its own.
// A name that is not here falls back to 0xFF 0xFF 0xFF (all switches off).
#ifndef CPS1_DIP_H
#define CPS1_DIP_H
#include <stdint.h>

struct Cps1Dip {
    const char *set;                 // MAME set name
    const char *title;               // start of the MRA's name (what the mra tool names a .rom after, when it is not the set name)
    uint8_t a, b, c;
};

static const Cps1Dip cps1_dips[] = {
    { "1941", "1941: Counter Attack", 0xFF, 0xFC, 0x9F },
    { "3wonders", "Three Wonders", 0xFF, 0x9A, 0x99 },
    { "captcomm", "Captain Commando", 0xFF, 0xF4, 0x9F },
    { "cawing", "Carrier Air Wing", 0xFF, 0xFC, 0xBF },
    { "cworld2j", "Adventure Quiz Capcom World 2", 0xFF, 0xFC, 0xFF },
    { "dynwar", "Dynasty Wars", 0xFF, 0xFF, 0xFF },
    { "ffight", "Final Fight", 0xFF, 0xF4, 0x9F },
    { "forgottn", "Forgotten Worlds", 0xFF, 0xFC, 0xFF },
    { "ghouls", "Ghouls'n Ghosts", 0xFF, 0xFD, 0xFF },
    { "gulunpa", "Gulun.Pa!", 0xFF, 0xFF, 0xDF },
    { "knights", "Knights of the Round", 0xFF, 0xFC, 0xBF },
    { "kod", "The King of Dragons", 0xFF, 0xFC, 0x9F },
    { "megaman", "Mega Man: The Power Battle", 0xFF, 0xFA, 0xFF },
    { "mercs", "Mercs", 0xFF, 0xFC, 0x9F },
    { "mpumpkin", "Magical Pumpkin: Puroland de Daibouken", 0xBE, 0xFB, 0xFF },
    { "msword", "Magic Sword: Heroic Fantasy", 0xFF, 0xBC, 0x9F },
    { "mtwins", "Mega Twins", 0xFF, 0xFC, 0xBF },
    { "nemo", "Nemo", 0xFF, 0xFC, 0x9F },
    { "pang3", "Pang! 3", 0xFF, 0xFF, 0xFF },
    { "pnickj", "Pnickies", 0xFF, 0xFC, 0xFF },
    { "pokonyan", "Pokonyan! Balloon", 0xBE, 0xFB, 0xFF },
    { "qad", "Quiz & Dragons: Capcom Quiz Game", 0xFF, 0xF4, 0xFF },
    { "qtono2j", "Quiz Tonosama no Yabou 2: Zenkoku-ban", 0xFF, 0xFC, 0xFF },
    { "sf2", "Street Fighter II: The World Warrior", 0xFF, 0xFC, 0x9F },
    { "sf2ce", "Street Fighter II': Champion Edition", 0xFF, 0xFC, 0x9F },
    { "sf2cre", "Street Fighter II': Champion Re-Edit", 0xFF, 0xFC, 0x9F },
    { "sf2hf", "Street Fighter II': Hyper Fighting", 0xFF, 0xFC, 0x9F },
    { "sf2hfsce", "Street Fighter II': Special Champion Edition", 0xFF, 0xFC, 0x9F },
    { "sfzch", "Street Fighter Zero", 0xFF, 0xFF, 0xFF },
    { "strider", "Strider", 0xFF, 0xFD, 0xFF },
    { "unsquad", "U.N. Squadron", 0xFF, 0xFC, 0x9F },
    { "varth", "Varth: Operation Thunderstorm", 0xFF, 0xF4, 0x9F },
    { "willow", "Willow", 0xFF, 0xFF, 0xFA },
};
#define CPS1_NDIPS ((int)(sizeof(cps1_dips) / sizeof(cps1_dips[0])))

#endif
