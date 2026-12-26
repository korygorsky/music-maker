// Printed by `lumora-measure --calibrate`: paste the whole of what it prints over this file.
import LumoraCore

extension InstrumentLevel {
    public static let measured: [Role: [Instrument: (synth: Sound, sampled: Sound?)]] = [
        .chords: [
            .synth: (Sound(-24.7, [.sustained: -0.8, .stabs: -2.1, .offbeat: -0.9, .pulse: -2.3, .syncopated: -0.8, .houseStabs: 0.0]), nil),
            .organ: (Sound(-17.5, [.sustained: 0.0, .stabs: -2.2, .offbeat: -1.2, .pulse: -4.1, .syncopated: -1.0, .houseStabs: -0.2]), Sound(-14.3, [.sustained: -0.3, .stabs: -1.7, .offbeat: -0.6, .pulse: -2.7, .syncopated: -0.7, .houseStabs: 0.0])),
            .housePiano: (Sound(-19.9, [.sustained: -8.1, .stabs: -2.1, .offbeat: -1.3, .pulse: 0.0, .syncopated: -0.8, .houseStabs: -0.5]), Sound(-20.5, [.sustained: -4.2, .stabs: -2.1, .offbeat: -0.9, .pulse: -0.8, .syncopated: -0.9, .houseStabs: 0.0])),
            .electricPiano: (Sound(-18.0, [.sustained: -4.6, .stabs: -2.0, .offbeat: -0.9, .pulse: -0.7, .syncopated: -0.8, .houseStabs: 0.0]), Sound(-22.4, [.sustained: -5.1, .stabs: -2.2, .offbeat: -1.0, .pulse: -0.6, .syncopated: -1.2, .houseStabs: 0.0])),
            .strings: (Sound(-24.6, [.sustained: 0.0, .stabs: -3.6, .offbeat: -2.3, .pulse: -10.4, .syncopated: -2.0, .houseStabs: -1.4]), Sound(-23.8, [.sustained: 0.0, .stabs: -4.6, .offbeat: -3.4, .pulse: -8.2, .syncopated: -3.3, .houseStabs: -2.5])),
            .pad: (Sound(-19.0, [.sustained: 0.0, .stabs: -9.9, .offbeat: -7.0, .pulse: -16.6, .syncopated: -6.1, .houseStabs: -3.6]), nil),
            .pluck: (Sound(-25.5, [.sustained: -1.2, .stabs: -0.9, .offbeat: -0.9, .pulse: 0.0, .syncopated: -0.8, .houseStabs: -0.7]), nil),
            .brass: (Sound(-19.8, [.sustained: -0.0, .stabs: -1.9, .offbeat: -0.9, .pulse: -3.4, .syncopated: -0.7, .houseStabs: 0.0]), Sound(-15.4, [.sustained: -1.3, .stabs: -2.1, .offbeat: -0.9, .pulse: -2.9, .syncopated: -0.9, .houseStabs: 0.0])),
        ],
        .keys: [
            .housePiano: (Sound(-19.8, [.houseStabs: -0.1, .stabs: -1.8, .offbeat: -1.1, .syncopated: -0.7, .sustained: -8.1, .pulse: 0.0]), Sound(-20.5, [.houseStabs: 0.0, .stabs: -2.1, .offbeat: -0.9, .syncopated: -0.9, .sustained: -4.2, .pulse: -0.8])),
            .electricPiano: (Sound(-18.0, [.houseStabs: 0.0, .stabs: -2.0, .offbeat: -0.9, .syncopated: -0.7, .sustained: -4.6, .pulse: -0.7]), Sound(-22.6, [.houseStabs: 0.0, .stabs: -2.1, .offbeat: -0.9, .syncopated: -0.9, .sustained: -4.9, .pulse: -0.4])),
            .organ: (Sound(-17.5, [.houseStabs: -0.2, .stabs: -2.2, .offbeat: -1.1, .syncopated: -1.0, .sustained: 0.0, .pulse: -4.1]), Sound(-14.3, [.houseStabs: 0.0, .stabs: -1.6, .offbeat: -0.6, .syncopated: -0.6, .sustained: -0.3, .pulse: -2.7])),
            .synth: (Sound(-24.8, [.houseStabs: 0.0, .stabs: -2.0, .offbeat: -0.9, .syncopated: -0.7, .sustained: -0.8, .pulse: -2.2]), nil),
            .pluck: (Sound(-25.4, [.houseStabs: -0.9, .stabs: -1.0, .offbeat: -1.1, .syncopated: -0.7, .sustained: -1.3, .pulse: 0.0]), nil),
            .strings: (Sound(-24.6, [.houseStabs: -1.4, .stabs: -3.6, .offbeat: -2.2, .syncopated: -2.0, .sustained: 0.0, .pulse: -10.4]), Sound(-23.8, [.houseStabs: -2.5, .stabs: -4.6, .offbeat: -3.4, .syncopated: -3.3, .sustained: 0.0, .pulse: -8.2])),
            .brass: (Sound(-19.7, [.houseStabs: 0.0, .stabs: -2.0, .offbeat: -1.0, .syncopated: -0.8, .sustained: -0.1, .pulse: -3.4]), Sound(-15.5, [.houseStabs: 0.0, .stabs: -2.1, .offbeat: -0.9, .syncopated: -0.9, .sustained: -1.3, .pulse: -2.9])),
        ],
        .pad: [
            .pad: (Sound(-18.1, [.sustained: 0.0, .pulse: -17.5]), nil),
            .strings: (Sound(-23.5, [.sustained: 0.0, .pulse: -11.5]), Sound(-22.4, [.sustained: 0.0, .pulse: -9.5])),
            .synth: (Sound(-24.5, [.sustained: 0.0, .pulse: -2.5]), nil),
            .organ: (Sound(-16.5, [.sustained: 0.0, .pulse: -5.1]), Sound(-14.0, [.sustained: 0.0, .pulse: -3.0])),
        ],
        .bass: [
            .synthBass: (Sound(-20.7, [.root: -0.2, .discoOctaves: -1.4, .live: -0.3, .walking: -1.8, .syncopated: 0.0, .offbeat: -0.2]), nil),
            .liveBass: (Sound(-17.8, [.root: -0.4, .discoOctaves: -1.2, .live: -0.2, .walking: -1.7, .syncopated: 0.0, .offbeat: -0.4]), Sound(-16.5, [.root: 0.0, .discoOctaves: -0.9, .live: -0.7, .walking: -2.9, .syncopated: -0.5, .offbeat: -0.0])),
            .subBass: (Sound(-14.9, [.root: -0.6, .discoOctaves: -1.9, .live: -0.5, .walking: -1.2, .syncopated: 0.0, .offbeat: -0.6]), nil),
            .acidBass: (Sound(-16.7, [.root: -0.2, .discoOctaves: -1.0, .live: 0.0, .walking: -1.9, .syncopated: -0.5, .offbeat: -0.4]), nil),
            .slapBass: (Sound(-21.8, [.root: -0.2, .discoOctaves: -1.0, .live: -0.3, .walking: -1.9, .syncopated: 0.0, .offbeat: -0.2]), Sound(-27.0, [.root: 0.0, .discoOctaves: -1.4, .live: -1.1, .walking: -4.1, .syncopated: -0.8, .offbeat: -0.0])),
        ],
        .arp: [
            .sparkle: (Sound(-25.1, [.up: -0.2, .down: 0.0, .updown: -0.3, .random: -0.1]), nil),
            .pluck: (Sound(-28.5, [.up: -0.2, .down: 0.0, .updown: -0.3, .random: -0.2]), nil),
            .bell: (Sound(-22.9, [.up: -0.1, .down: 0.0, .updown: -0.1, .random: -0.1]), Sound(-26.6, [.up: -1.5, .down: 0.0, .updown: -1.3, .random: -1.2])),
            .synth: (Sound(-30.5, [.up: -0.2, .down: 0.0, .updown: -0.2, .random: -0.0]), nil),
        ],
        .lead: [
            .sawLead: (Sound(-29.9, [.melody: 0.0]), nil),
            .squareLead: (Sound(-22.9, [.melody: 0.0]), nil),
            .flute: (Sound(-18.0, [.melody: 0.0]), Sound(-20.9, [.melody: 0.0])),
            .whistle: (Sound(-17.8, [.melody: 0.0]), Sound(-18.2, [.melody: 0.0])),
            .synth: (Sound(-33.2, [.melody: 0.0]), nil),
        ],
        .vocal: [
            .femaleVocal: (Sound(-29.7, [.melody: 0.0]), nil),
            .maleVocal: (Sound(-27.7, [.melody: 0.0]), nil),
            .choir: (Sound(-25.3, [.melody: 0.0]), nil),
        ],
        .drums: [
            .kit909: (Sound(-24.4, [.fourOnFloor: 1.3, .disco: 2.3, .house: 2.2, .liveGroove: 2.6, .breakbeat: 1.2, .halftime: -0.8]), Sound(-24.2, [.fourOnFloor: -0.1, .disco: 0.6, .house: 0.5, .liveGroove: 1.3, .breakbeat: 0.1, .halftime: -1.4])),
            .kit808: (Sound(-24.3, [.fourOnFloor: 1.9, .disco: 2.6, .house: 2.6, .liveGroove: 2.8, .breakbeat: 1.5, .halftime: -0.4]), Sound(-23.2, [.fourOnFloor: -0.8, .disco: 4.5, .house: 4.6, .liveGroove: 3.6, .breakbeat: 1.8, .halftime: 1.2])),
            .kitLive: (Sound(-24.5, [.fourOnFloor: 1.0, .disco: 2.4, .house: 2.2, .liveGroove: 2.6, .breakbeat: 1.1, .halftime: -0.6]), Sound(-25.6, [.fourOnFloor: -0.8, .disco: 3.4, .house: 3.6, .liveGroove: 1.8, .breakbeat: 0.2, .halftime: -1.1])),
            .kitDisco: (Sound(-24.4, [.fourOnFloor: 0.6, .disco: 2.0, .house: 1.9, .liveGroove: 2.3, .breakbeat: 0.7, .halftime: -1.1]), Sound(-24.1, [.fourOnFloor: -0.5, .disco: 5.5, .house: 5.6, .liveGroove: 3.1, .breakbeat: 1.1, .halftime: 0.2])),
        ],
        .perc: [
            .tambourine: (Sound(-24.5, [.eighths: -3.5, .sixteenths: -1.2, .offbeats: -4.3, .backbeat: -4.4, .quarters: -4.4]), Sound(-28.2, [.eighths: -0.4, .sixteenths: 1.6, .offbeats: -1.1, .backbeat: -1.2, .quarters: -1.1])),
            .shaker: (Sound(-30.0, [.eighths: -3.4, .sixteenths: -1.2, .offbeats: -3.8, .backbeat: -4.0, .quarters: -3.9]), Sound(-31.6, [.eighths: 0.4, .sixteenths: 2.4, .offbeats: -0.1, .backbeat: -0.0, .quarters: -0.1])),
            .clap: (Sound(-36.0, [.eighths: -1.6, .sixteenths: 0.5, .offbeats: -2.5, .backbeat: -2.5, .quarters: -2.6]), Sound(-36.6, [.eighths: 3.2, .sixteenths: 5.2, .offbeats: 2.6, .backbeat: 2.5, .quarters: 2.5])),
            .cowbell: (Sound(-31.8, [.eighths: 0.7, .sixteenths: 2.9, .offbeats: -0.2, .backbeat: -0.3, .quarters: -0.3]), Sound(-37.7, [.eighths: 2.5, .sixteenths: 4.5, .offbeats: 2.1, .backbeat: 2.0, .quarters: 2.1])),
            .conga: (Sound(-25.4, [.eighths: 3.2, .sixteenths: 5.4, .offbeats: 2.0, .backbeat: 1.7, .quarters: 1.9]), Sound(-25.0, [.eighths: 0.7, .sixteenths: 3.1, .offbeats: -0.5, .backbeat: -0.6, .quarters: -0.6])),
            .rimshot: (Sound(-21.9, [.eighths: -7.5, .sixteenths: -5.3, .offbeats: -8.0, .backbeat: -8.1, .quarters: -8.0]), Sound(-31.6, [.eighths: -0.6, .sixteenths: 1.4, .offbeats: -0.9, .backbeat: -1.0, .quarters: -1.0])),
            .openHat: (Sound(-28.0, [.eighths: 1.6, .sixteenths: 4.0, .offbeats: 0.3, .backbeat: 0.3, .quarters: 0.2]), Sound(-29.1, [.eighths: 6.4, .sixteenths: 8.4, .offbeats: 4.9, .backbeat: 4.0, .quarters: 4.9])),
        ],
    ]
}
