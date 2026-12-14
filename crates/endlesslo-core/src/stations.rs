use rand::seq::SliceRandom;
use rand::Rng;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum AmbientProfile {
    VinylTape,
    SoftRain,
    AnalogChorusAir,
    BreezeStream,
    CoastalSurf,
    CosmicTape,
    HearthCrackle,
    LibraryAir,
    TapeMist,
    CartridgeHum,
    GladeWind,
    WarmNightRoom,
}

#[derive(Debug, Clone, Serialize)]
pub struct StationSummary {
    pub index: usize,
    pub id: &'static str,
    /// Strictly 4-character Chinese station name (`四个字的名称`).
    pub name: &'static str,
    pub subtitle: &'static str,
    pub style_tag: &'static str,
    pub bpm_range: (u32, u32),
    pub color_primary: [f32; 3],
    pub color_secondary: [f32; 3],
    pub color_accent: [f32; 3],
}

pub struct StationSpec {
    pub id: &'static str,
    /// Strictly 4-character Chinese name!
    pub name: &'static str,
    pub subtitle: &'static str,
    pub style_tag: &'static str,
    pub bpm_range: (u32, u32),
    pub ambient: AmbientProfile,
    pub color_primary: [f32; 3],
    pub color_secondary: [f32; 3],
    pub color_accent: [f32; 3],
    pub keys: &'static [&'static str],
    pub leads: &'static [&'static str],
    pub harmonies: &'static [&'static str],
    pub drums: &'static [&'static str],
    pub basses: &'static [&'static str],
    pub textures: &'static [&'static str],
}

#[derive(Debug, Clone)]
pub struct GeneratedTrackRecipe {
    pub station_id: &'static str,
    pub prompt: String,
    pub bpm: f32,
    pub keyscale: String,
    pub duration_seconds: f32,
    pub seed: u64,
}

pub static STATIONS: &[StationSpec] = &[
    // 1. 深夜自习 — Classic Boom-Bap Study Lo-Fi / Chillhop
    StationSpec {
        id: "study_desk",
        name: "深夜自习",
        subtitle: "Warm Rhodes · Laid-back Boom-Bap",
        style_tag: "Classic Study Lo-Fi",
        bpm_range: (68, 76),
        ambient: AmbientProfile::VinylTape,
        color_primary: [0.07, 0.09, 0.20],
        color_secondary: [0.90, 0.56, 0.24],
        color_accent: [0.42, 0.30, 0.64],
        keys: &[
            "F major", "D minor", "Bb major", "G minor", "Eb major", "C minor",
        ],
        leads: &[
            "warm vintage Fender Rhodes electric piano melody",
            "intimate upright felt piano motif with soft hammer touch",
            "mellow Wurlitzer 200A electric keys with gentle tremolo",
            "muted clean hollow-body electric guitar gentle phrasing",
            "soft celesta and warm Rhodes layered harmonic bells",
        ],
        harmonies: &[
            "nostalgic jazz-lofi maj7 and min9 chord progression",
            "warm extended chillhop chords with a gentle stereo spread",
            "soothing late-night study chord voicings with subtle chorus",
            "gentle bittersweet nostalgic harmony with lush low-mid warmth",
        ],
        drums: &[
            "laid-back MPC boom-bap lo-fi drum groove with soft rimshot",
            "mellow muted snare and relaxed swung hi-hats",
            "gentle brushed lo-fi hip-hop beat with soft pillowy kick",
            "minimalist unhurried chillhop percussion loop",
        ],
        basses: &[
            "warm round muted electric P-bass",
            "deep smooth sine-warmth upright sub bass",
            "gentle woody acoustic bass line",
        ],
        textures: &[
            "cozy desk-lamp glow and intimate studio acoustics",
            "short stereo room reflections around the keys",
            "soft rounded tones with delicate upper harmonics",
        ],
    },
    // 2. 雨夜爵士 — Rainy Cafe Jazzhop & Neo-Soul Lo-Fi
    StationSpec {
        id: "rainy_jazz",
        name: "雨夜爵士",
        subtitle: "Velvet Jazz Chords · Brushed Groove",
        style_tag: "Rainy Jazzhop",
        bpm_range: (64, 73),
        ambient: AmbientProfile::SoftRain,
        color_primary: [0.05, 0.12, 0.18],
        color_secondary: [0.78, 0.54, 0.28],
        color_accent: [0.18, 0.48, 0.56],
        keys: &[
            "Ab major", "F minor", "Db major", "Bb minor", "Eb major", "C minor",
        ],
        leads: &[
            "warm hollow-body archtop jazz guitar chord-melody",
            "velvety acoustic grand piano played softly with felt damper",
            "mellow vibraphone and Rhodes duet with lush sustain",
            "distant warm muted flugelhorn and soft jazz piano counter-melody",
            "silky neo-soul Rhodes Mk1 voicings with gentle pitch drift",
        ],
        harmonies: &[
            "rich extended 9th, 11th, and 13th cool-jazz lo-fi harmony",
            "smoky late-night Tokyo jazz-cafe chord changes",
            "relaxed Blue-Note inspired lo-fi jazzhop progression",
            "warm neo-soul jazz voicings with smooth voice-leading",
        ],
        drums: &[
            "soft jazz brush snare sweep and lazy swung ride cymbal",
            "intimate cafe jazzhop rimshot groove with subtle ghost notes",
            "relaxed swung lo-fi jazz drum kit recorded with warm ribbon mics",
            "mellow jazzhop pocket beat with light shaker",
        ],
        basses: &[
            "warm walking upright double bass",
            "round fretless jazz bass playing smooth roots and fifths",
            "mellow acoustic upright bass with soft finger pluck",
        ],
        textures: &[
            "cozy rainy midnight window atmosphere and warm ribbon-mic tone",
            "intimate wood-paneled cafe acoustics and natural cymbal decay",
            "velvet smoky stereo ambience ideal for calm concentration",
        ],
    },
    // 3. 霓虹漫游 — Synth-Chill / Vapor-LoFi / Coding Chillwave
    StationSpec {
        id: "neon_drift",
        name: "霓虹漫游",
        subtitle: "Analog Synth Pads · Nocturnal Flow",
        style_tag: "Synth-Chill Lo-Fi",
        bpm_range: (74, 83),
        ambient: AmbientProfile::AnalogChorusAir,
        color_primary: [0.10, 0.05, 0.22],
        color_secondary: [0.10, 0.78, 0.88],
        color_accent: [0.76, 0.22, 0.64],
        keys: &[
            "A minor", "F# minor", "C# minor", "E minor", "B minor", "D minor",
        ],
        leads: &[
            "dreamy analog Juno-106 chorus synth lead and glassy FM bell plucks",
            "warm Prophet-5 poly-synth chords with gentle slow filter sweep",
            "floating ambient modular pluck arpeggio with stereo delay",
            "retro-futuristic warm electric keys layered with silky analog pad",
            "soft vapor-chill analog synthesizer motif with lush reverb tail",
        ],
        harmonies: &[
            "hypnotic nocturnal synth-lofi minor9 chord progression",
            "warm Lush chillwave and downtempo coding ambient chords",
            "floating futuristic lo-fi electronic harmony with wide stereo chorus",
            "dreamy nostalgic analog synth voicings",
        ],
        drums: &[
            "soft downtempo electronic lo-fi beat with warm analog 808 kick and crisp rim",
            "relaxed chillwave drum machine groove with a soft attack and clear cymbals",
            "minimalist deep-coding pulse with soft muted snare and subtle percussion",
            "smooth nocturnal lo-fi electronic groove",
        ],
        basses: &[
            "warm velvety analog Moog sub-bass glide",
            "deep round Juno synth bass pulse",
            "smooth warm rounded electronic bassline",
        ],
        textures: &[
            "futuristic nocturnal skyline ambience with subtle stereo synth shimmer",
            "wide lush shimmer reverb and soothing analog warmth for deep coding flow",
            "weightless neon horizon atmosphere with a smooth airy top end",
        ],
    },
    // 4. 竹林茶室 — Zen Oriental Acoustic & Tea-House Lo-Fi
    StationSpec {
        id: "bamboo_tea",
        name: "竹林茶室",
        subtitle: "Plucked Strings · Zen Acoustic Air",
        style_tag: "Oriental Zen Lo-Fi",
        bpm_range: (60, 69),
        ambient: AmbientProfile::BreezeStream,
        color_primary: [0.05, 0.13, 0.11],
        color_secondary: [0.28, 0.70, 0.54],
        color_accent: [0.84, 0.75, 0.52],
        keys: &[
            "D major", "B minor", "G major", "E minor", "A major", "F# minor",
        ],
        leads: &[
            "delicate plucked guzheng and warm nylon acoustic guitar harmonics",
            "serene koto pentatonic melody paired with intimate felt piano",
            "gentle bamboo xiao flute breath and soft plucked zither notes",
            "minimalist guqin overtones blended with warm Rhodes chords",
            "tranquil East-Asian acoustic harp and soft wooden marimba droplets",
        ],
        harmonies: &[
            "peaceful modal pentatonic lo-fi harmony with open fifths and maj7 warmth",
            "serene meditative tea-house chord progression",
            "airy organic acoustic lo-fi voicings with spacious natural resonance",
            "contemplative Zen garden ambient lo-fi chords",
        ],
        drums: &[
            "ultra-gentle organic lo-fi beat with soft woodblock, shaker, and muted kick",
            "minimalist Zen chillhop percussion with brushed frame drum",
            "unhurried meditative lo-fi pulse with soft bamboo percussion accents",
            "feather-light downtempo organic rhythm",
        ],
        basses: &[
            "warm understated upright acoustic bass",
            "deep gentle sine sub-bass grounding the acoustic strings",
            "softly plucked warm acoustic bass",
        ],
        textures: &[
            "tranquil mountain tea-house acoustics and delicate string resonance",
            "serene misty bamboo courtyard space for calm mindful study",
            "natural wooden chamber resonance with crystal-clean calm dynamics",
        ],
    },
    // 5. 海风午后 — Sunlit Coastal Bossa & Nylon Guitar Chill-LoFi
    StationSpec {
        id: "ocean_breeze",
        name: "海风午后",
        subtitle: "Nylon Bossa Guitar · Sunlit Chill",
        style_tag: "Bossa Guitar Lo-Fi",
        bpm_range: (72, 81),
        ambient: AmbientProfile::CoastalSurf,
        color_primary: [0.05, 0.16, 0.23],
        color_secondary: [0.16, 0.70, 0.72],
        color_accent: [0.94, 0.54, 0.38],
        keys: &[
            "G major", "C major", "F major", "A minor", "D minor", "Bb major",
        ],
        leads: &[
            "warm fingerstyle nylon-string bossa nova guitar chords and gentle melody",
            "sunlit acoustic classical guitar paired with creamy Rhodes electric piano",
            "breezy clean jazz-bossa guitar and soft vibraphone bell accents",
            "intimate nylon guitar harmonics with warm Wurlitzer counter-chords",
        ],
        harmonies: &[
            "breezy bossa-lofi 6/9 and maj7 coastal chord progression",
            "warm sunlit afternoon chillhop harmony with gentle tropical jazz color",
            "relaxed soothing acoustic bossa-chill voicings",
        ],
        drums: &[
            "gentle bossa-lofi cross-stick rimshot, soft shaker, and warm rounded kick",
            "relaxed coastal chillhop beat with brushed snare and subtle cabasa",
            "laid-back sunny afternoon lo-fi groove",
        ],
        basses: &[
            "smooth melodic warm fingerstyle electric bass",
            "round upright acoustic bossa bass playing gentle syncopated roots",
            "mellow warm low-end bass guitar",
        ],
        textures: &[
            "breezy sunlit veranda atmosphere with clear natural guitar resonance",
            "open coastal airiness and gentle relaxing lo-fi warmth",
            "effortless afternoon calm tailored for pleasant creative work",
        ],
    },
    // 6. 星尘冥想 — Deep Space Pads & Felt-Piano Ambient Lo-Fi
    StationSpec {
        id: "stardust_zen",
        name: "星尘冥想",
        subtitle: "Floating Pads · Weightless Felt Piano",
        style_tag: "Ambient Lo-Fi",
        bpm_range: (56, 65),
        ambient: AmbientProfile::CosmicTape,
        color_primary: [0.04, 0.05, 0.12],
        color_secondary: [0.54, 0.64, 0.90],
        color_accent: [0.36, 0.30, 0.76],
        keys: &[
            "C major", "A minor", "E major", "Db major", "F major", "Ab major",
        ],
        leads: &[
            "weightless intimate felt piano droplets over slowly evolving warm pads",
            "slow ambient Rhodes chords washed in gentle granular shimmer",
            "delicate soft piano notes floating above warm analog string-machine clouds",
            "minimalist meditative harmonic bells and slowly cycling warm chords",
        ],
        harmonies: &[
            "spacious suspended sus2 and maj9 ambient lo-fi harmony",
            "slow-breathing deep-focus ambient chord clouds",
            "serene weightless cosmic lullaby voicings with zero dissonance",
        ],
        drums: &[
            "ultra-minimal heartbeat lo-fi sub-kick and whisper-soft distant rim tap",
            "barely-there ambient micro-percussion pulse with a soft mallet attack",
            "gentle slow-motion meditative lo-fi rhythm",
        ],
        basses: &[
            "deep enveloping warm sine sub-bass drone",
            "soft sustained analog bass cushion",
        ],
        textures: &[
            "vast peaceful starlight ambience and a deep velvet reverb tail",
            "deep zero-distraction meditative soundstage for intense focus or contemplation",
            "floating weightless nocturnal serenity",
        ],
    },
    // 7. 暖炉木屋 — Cozy Autumn Cabin Folk & Acoustic Guitar Lo-Fi
    StationSpec {
        id: "cabin_folk",
        name: "暖炉木屋",
        subtitle: "Acoustic Folk Guitar · Hearth Warmth",
        style_tag: "Cabin Folk Lo-Fi",
        bpm_range: (64, 72),
        ambient: AmbientProfile::HearthCrackle,
        color_primary: [0.11, 0.06, 0.04],
        color_secondary: [0.88, 0.44, 0.16],
        color_accent: [0.66, 0.34, 0.18],
        keys: &[
            "G major", "D major", "C major", "E minor", "A minor", "F major",
        ],
        leads: &[
            "warm fingerpicked steel-string acoustic folk guitar melody with natural wood resonance",
            "intimate parlor acoustic guitar paired with mellow bowed cello counter-melody",
            "gentle acoustic folk guitar harmonics layered with soft upright felt piano",
            "tender fingerstyle folk guitar and delicate warm mandolin accents",
        ],
        harmonies: &[
            "cozy autumn cabin folk-lofi add9 and maj7 chord progression",
            "warm fireside acoustic harmony with rich wooden body tone",
            "nostalgic gentle indie-folk chord voicings tailored for calm work",
        ],
        drums: &[
            "feather-soft brushed snare, muted woody kick, and subtle organic shaker",
            "gentle unhurried folk-chillhop beat with soft rim clicks",
            "minimalist warm acoustic cabin percussion groove",
        ],
        basses: &[
            "warm woody upright acoustic bass",
            "round gentle acoustic bass guitar",
            "mellow sustained cello low notes and soft plucked bass",
        ],
        textures: &[
            "cozy timber cabin warmth with subtle hearth glow and natural wood reflections",
            "gentle autumn fireside room ambience ideal for relaxed study and reading",
            "intimate warm wood-chamber acoustics with delicate string detail",
        ],
    },
    // 8. 书房弦音 — Soft Neoclassical Felt Piano & Chamber Strings Lo-Fi
    StationSpec {
        id: "chamber_keys",
        name: "书房弦音",
        subtitle: "Felt Piano · Chamber Strings",
        style_tag: "Neoclassical Lo-Fi",
        bpm_range: (58, 67),
        ambient: AmbientProfile::LibraryAir,
        color_primary: [0.10, 0.06, 0.09],
        color_secondary: [0.82, 0.68, 0.42],
        color_accent: [0.56, 0.24, 0.30],
        keys: &[
            "C major", "A minor", "F major", "D minor", "Bb major", "G minor",
        ],
        leads: &[
            "expressive intimate felt upright piano melody in serene neoclassical style",
            "warm muted solo cello and soft acoustic piano tender duet",
            "delicate impressionist piano arpeggios with gentle chamber violin swell",
            "mellow antique parlor piano with lyrical unhurried phrasing",
        ],
        harmonies: &[
            "tender neoclassical ambient-lofi chord progression with warm suspensions",
            "serene chamber-string and piano voicings with smooth classical voice-leading",
            "contemplative quiet study-room harmony with gentle nostalgic warmth",
        ],
        drums: &[
            "barely-there whisper-soft brushed pulse and muted felt tap",
            "ultra-subtle organic lo-fi rhythm resting softly beneath the strings",
            "minimal gentle heartbeat percussion with a soft rounded attack",
        ],
        basses: &[
            "warm bowed chamber cello and upright double bass foundation",
            "deep soft acoustic contrabass resonance",
            "gentle low piano octaves supported by mellow upright bass",
        ],
        textures: &[
            "quiet wood-paneled library acoustics with a natural piano decay",
            "intimate chamber room reverb and silky string harmonics",
            "serene scholarly calm tailored for deep reading, writing, and study",
        ],
    },
    // 9. 梦泡微光 — Gentle Dream-Pop & Bedroom Indie Clean Guitar Lo-Fi
    StationSpec {
        id: "dream_haze",
        name: "梦泡微光",
        subtitle: "Clean Reverb Guitar · Soft Haze",
        style_tag: "Dream-Pop Lo-Fi",
        bpm_range: (64, 74),
        ambient: AmbientProfile::TapeMist,
        color_primary: [0.09, 0.07, 0.19],
        color_secondary: [0.86, 0.46, 0.58],
        color_accent: [0.46, 0.40, 0.80],
        keys: &[
            "E major", "C# minor", "A major", "F# minor", "D major", "B minor",
        ],
        leads: &[
            "shimmering clean chorus-drenched electric guitar melody with lush soft reverb",
            "dreamy bedroom-indie clean hollow-body guitar arpeggios",
            "soft hazy clean electric guitar harmonics paired with warm analog pad",
            "mellow nostalgic clean electric guitar phrasing with gentle stereo delay",
        ],
        harmonies: &[
            "lush dreamy maj7 and add9 bedroom-pop lo-fi chord clouds",
            "hazy pastel twilight dream-pop progression with wide gentle stereo chorus",
            "warm soothing indie-chill harmony with clean sustained chords",
        ],
        drums: &[
            "relaxed soft bedroom lo-fi drum groove with airy muted snare",
            "gentle laid-back indie chillhop beat with warm rounded kick",
            "dreamy unhurried pocket groove with soft brushed hi-hats",
        ],
        basses: &[
            "smooth melodic warm chorus-kissed electric bass",
            "round soft muted electric P-bass gliding gently",
            "mellow warm analog bass underpinning the airy guitars",
        ],
        textures: &[
            "dreamy pastel twilight atmosphere with subtle guitar vibrato",
            "silky airy reverb bloom and gentle analog warmth for easy listening",
            "comforting sunlit bedroom window haze with a smooth airy top end",
        ],
    },
    // 10. 像素小镇 — Cozy 16-Bit Nostalgic Console & Town-Theme Lo-Fi
    StationSpec {
        id: "cozy_pixel",
        name: "像素小镇",
        subtitle: "Cozy 16-Bit Keys · Retro Calm",
        style_tag: "Cozy Retro Lo-Fi",
        bpm_range: (68, 77),
        ambient: AmbientProfile::CartridgeHum,
        color_primary: [0.04, 0.11, 0.16],
        color_secondary: [0.28, 0.80, 0.64],
        color_accent: [0.92, 0.72, 0.30],
        keys: &[
            "C major", "G major", "F major", "D major", "A minor", "E minor",
        ],
        leads: &[
            "cozy warm 16-bit retro console electric piano and soft music-box bell melody",
            "gentle nostalgic retro marimba and rounded triangle-wave lead",
            "peaceful classic RPG evening-town Rhodes and delicate celesta notes",
            "soft mellow 16-bit plucked harp and warm kalimba-like FM chime motif",
        ],
        harmonies: &[
            "comforting nostalgic retro-town maj7 and 6/9 chord progression",
            "gentle wholesome 16-bit chillhop harmony with mellow sustained voicings",
            "soothing cozy-console chord voicings with warm nostalgic charm",
        ],
        drums: &[
            "soft chillhop beat blended with delicate retro percussion",
            "relaxed cozy game-lofi snare and warm pillowy kick",
            "gentle unhurried retro-beat groove with light shaker",
        ],
        basses: &[
            "warm rounded 16-bit triangle-sine retro bassline",
            "smooth cozy mellow synth-electric bass",
            "gentle calm legato melodic bass",
        ],
        textures: &[
            "nostalgic evening retro-console living room warmth with smooth analog softness",
            "gentle 16-bit timbres with a clear bell-like upper register",
            "charming peaceful easy-listening atmosphere for pleasant work and coding",
        ],
    },
    // 11. 秘境竖琴 — Cozy Celtic Harp & Woodland Acoustic Fantasy Lo-Fi
    StationSpec {
        id: "meadow_harp",
        name: "秘境竖琴",
        subtitle: "Celtic Harp · Woodland Breeze",
        style_tag: "Fantasy Acoustic Lo-Fi",
        bpm_range: (60, 70),
        ambient: AmbientProfile::GladeWind,
        color_primary: [0.04, 0.12, 0.08],
        color_secondary: [0.38, 0.76, 0.44],
        color_accent: [0.82, 0.72, 0.34],
        keys: &[
            "D major", "G major", "A minor", "E minor", "C major", "B minor",
        ],
        leads: &[
            "delicate plucked Celtic folk harp arpeggios and warm nylon lute notes",
            "serene woodland acoustic harp paired with gentle airy low whistle breath",
            "tranquil acoustic lute and soft wooden flute counter-melody",
            "mellow storybook parlor harp and warm acoustic guitar harmonics",
        ],
        harmonies: &[
            "peaceful modal folk-fantasy lo-fi harmony with open fifths and luminous maj7 warmth",
            "gentle sunlit woodland glade chord progression",
            "airy tranquil acoustic fantasy-chill voicings with natural resonance",
        ],
        drums: &[
            "whisper-light brushed frame drum and soft organic shaker",
            "minimalist woodland lo-fi pulse with muted wooden rim and pillowy kick",
            "ultra-gentle unhurried organic percussion groove",
        ],
        basses: &[
            "warm understated upright acoustic bass",
            "soft deep wood-cello and warm sine sub-bass",
            "gently plucked acoustic folk bass",
        ],
        textures: &[
            "serene sunlit forest glade resonance with a clear, warm stereo image",
            "airy peaceful storybook study-room ambience without any tavern clamor",
            "tranquil natural acoustic clarity ideal for calm creative immersion",
        ],
    },
    // 12. 晚安柔琴 — Ultra-Gentle Sleepy Bedroom & Late-Night Lullaby Lo-Fi
    StationSpec {
        id: "sleepy_glow",
        name: "晚安柔琴",
        subtitle: "Warm Night Keys · Sleepy Pulse",
        style_tag: "Sleepy Lo-Fi",
        bpm_range: (55, 63),
        ambient: AmbientProfile::WarmNightRoom,
        color_primary: [0.05, 0.06, 0.14],
        color_secondary: [0.84, 0.64, 0.38],
        color_accent: [0.34, 0.38, 0.62],
        keys: &[
            "F major", "Bb major", "Eb major", "D minor", "C major", "G minor",
        ],
        leads: &[
            "drowsy warm mellow Rhodes electric piano with slow tender decay",
            "whisper-soft muted electric guitar and felt piano lullaby motif",
            "sleepy late-night upright piano played very softly with warm blanket tone",
            "slow comforting Wurlitzer chords with delicate soft music-box overtones",
        ],
        harmonies: &[
            "soothing lullaby-warm maj7 and add9 sleepy lo-fi chord progression",
            "ultra-gentle slow nocturnal bedroom harmony with soft sustained voicings",
            "comforting late-night chords with serene effortless resolution",
        ],
        drums: &[
            "very sparse slow sleepy lo-fi beat with pillowy kick and whisper snare",
            "feather-soft drowsy chillhop pulse barely brushing the background",
            "ultra-relaxed slow bedroom rhythm with warm muted rimshot",
        ],
        basses: &[
            "deep cozy round sine sub-bass cushion",
            "warm whisper-soft muted electric bass",
            "enveloping gentle bass resonance",
        ],
        textures: &[
            "warm bedside lamp midnight bedroom stillness with a short velvet room reverb",
            "silky legato textures with soft, rounded attacks",
            "deeply comforting easy-listening atmosphere for late-night calm and unwinding",
        ],
    },
];

pub fn station_summaries() -> Vec<StationSummary> {
    STATIONS
        .iter()
        .enumerate()
        .map(|(index, s)| StationSummary {
            index,
            id: s.id,
            name: s.name,
            subtitle: s.subtitle,
            style_tag: s.style_tag,
            bpm_range: s.bpm_range,
            color_primary: s.color_primary,
            color_secondary: s.color_secondary,
            color_accent: s.color_accent,
        })
        .collect()
}

pub fn compose_random_recipe(station: &StationSpec) -> GeneratedTrackRecipe {
    let mut rng = rand::thread_rng();
    let bpm = rng.gen_range(station.bpm_range.0..=station.bpm_range.1) as f32;
    // Plan complete eight-bar phrases in 4/4. Both live and pre-warmed tracks
    // use the same two-to-three-minute target. The model can end a song early.
    let phrase_sec = 8.0 * 4.0 * 60.0 / bpm;
    let min_phrases = (120.0 / phrase_sec).ceil() as u32;
    let max_phrases = (180.0 / phrase_sec).floor() as u32;
    let duration_seconds = rng.gen_range(min_phrases..=max_phrases) as f32 * phrase_sec;
    let seed: u64 = rng.gen_range(1..2_000_000_000);

    let keyscale = (*station.keys.choose(&mut rng).unwrap_or(&"F major")).to_string();
    let lead = *station.leads.choose(&mut rng).unwrap();
    let harmony = *station.harmonies.choose(&mut rng).unwrap();
    let drum = *station.drums.choose(&mut rng).unwrap();
    let bass = *station.basses.choose(&mut rng).unwrap();
    let texture = *station.textures.choose(&mut rng).unwrap();

    // Strictly instrumental, relaxing, zero-vocal focus music prompt
    let prompt = format!(
        "Relaxing {style}, {lead}, {harmony}, {drum}, {bass}, {texture}, a gentle intro, an evolving theme, a contrasting middle and a reprise, a four-bar outro where the rhythm settles and stops, a resolved final chord with space for its full decay, clean stereo studio recording with a quiet background and natural dynamics, purely instrumental background music for deep work and study, strictly no vocals, no singing, no voice",
        style = station.style_tag,
    );

    GeneratedTrackRecipe {
        station_id: station.id,
        prompt,
        bpm,
        keyscale,
        duration_seconds,
        seed,
    }
}
