import Foundation

/// What everyday words mean to TMDB: genres, topics (TMDB keywords), languages, and words that say nothing about the title.
enum AskWords {
    enum Meaning: Equatable, Sendable {
        case genres([String]), topic(String), genreAndTopic(String, String)
        case kind(AskRequest.Kind), show(String), language(String), styled(String, String?, AskRequest.Kind?)
        case rated(Double), best, hiddenGem, bad, recent, newest, old, popular, short, long, nothing
    }

    static func meaning(of phrase: String) -> Meaning? { meanings[phrase] }

    /// The TMDB keyword names a topic stands for; any of them counts. A topic that isn't here is looked up as it is.
    static func keywordNames(for topic: String) -> [String] { topics[topic] ?? [topic] }

    static let kindNouns: Set = ["movie", "movies", "film", "films", "flick", "flicks", "show", "shows", "series", "tv", "sitcom", "sitcoms",
                                 "documentary", "documentaries", "anime", "cartoon", "cartoons", "miniseries", "musical", "musicals",
                                 "comedies", "thrillers", "dramas", "romcoms", "westerns", "mysteries", "slashers"]
    static let negations: Set = ["not", "no", "without", "isnt", "arent", "less", "never", "nothing", "except", "dont", "avoid", "hate"]
    /// Kept inside a topic ("end of the world"), never at its ends.
    static let connectors: Set = ["of", "the"]

    private static let topics: [String: [String]] = [
        "gore": ["gore", "splatter", "body horror", "blood"],
        "jump scares": ["jump scare", "jumpscare"],
        "ghosts": ["ghost", "haunted house", "haunting", "ghost story", "paranormal"],
        "possession": ["demonic possession", "possession", "exorcism", "demon"],
        "slasher": ["slasher", "masked killer"],
        "zombies": ["zombie", "zombie apocalypse"],
        "vampires": ["vampire"], "werewolves": ["werewolf"], "monsters": ["monster", "creature", "giant monster", "kaiju"],
        "witches": ["witch", "witchcraft"], "aliens": ["alien", "alien invasion", "extraterrestrial"], "dinosaurs": ["dinosaur"],
        "sharks": ["shark", "shark attack", "killer shark"], "robots": ["robot", "android", "artificial intelligence (a.i.)"],
        "space": ["outer space", "space", "space travel", "astronaut", "spacecraft"],
        "time travel": ["time travel", "time machine"], "time loop": ["time loop"],
        "heist": ["heist", "bank heist", "bank robbery", "caper", "robbery"], "con artists": ["con artist", "scam", "con man"],
        "superheroes": ["superhero", "superhero team", "based on comic"], "spies": ["spy", "espionage", "secret agent"],
        "serial killers": ["serial killer"], "detectives": ["detective", "private detective", "investigation", "police detective"],
        "whodunit": ["whodunit", "murder mystery"], "plot twist": ["plot twist", "twist ending", "surprise ending", "twist"],
        "mind-bending": ["mind bending", "surrealism", "nonlinear timeline", "psychological thriller", "dream"],
        "psychological": ["psychological thriller", "psychological horror", "psychological"],
        "feel-good": ["feel good", "feelgood", "heartwarming", "uplifting", "hopeful", "friendship"],
        "sad": ["tearjerker", "sad", "grief", "terminal illness"],
        "dark": ["dark", "neo-noir", "bleak", "dystopia"], "dark comedy": ["dark comedy", "black comedy", "satire"],
        "parody": ["parody", "spoof"], "revenge": ["revenge", "vengeance"], "survival": ["survival", "survival horror", "stranded", "wilderness"],
        "dystopia": ["dystopia", "dystopian future"], "end of the world": ["apocalypse", "end of the world", "post-apocalyptic future"],
        "disaster": ["disaster", "natural disaster", "disaster movie"], "gangsters": ["gangster", "mafia", "organized crime", "mobster"],
        "drugs": ["drugs", "drug dealer", "drug cartel", "drug trafficking"], "prison": ["prison", "prison escape", "prisoner"],
        "courtroom": ["courtroom", "lawyer", "trial", "courtroom drama"], "true story": ["based on true story", "biography"],
        "based on a book": ["based on novel or book"], "video games": ["based on video game", "video game"],
        "sports": ["sports", "sport", "football (soccer)", "basketball", "baseball", "american football", "boxing"],
        "boxing": ["boxing", "boxer"], "martial arts": ["martial arts", "kung fu"], "cars": ["car race", "street race", "racing", "car chase"],
        "high school": ["high school", "teenager", "coming of age"], "coming of age": ["coming of age"],
        "christmas": ["christmas", "holiday"], "halloween": ["halloween"], "wedding": ["wedding"], "road trip": ["road trip"],
        "dogs": ["dog", "human animal relationship"], "cats": ["cat"], "animals": ["animal", "wildlife", "talking animal"],
        "pirates": ["pirate"], "magic": ["magic", "wizard", "magician"], "dragons": ["dragon"], "medieval": ["knight", "medieval", "castle"],
        "samurai": ["samurai"], "ancient rome": ["ancient rome", "gladiator", "roman empire"], "world war ii": ["world war ii"],
        "world war i": ["world war i"], "vietnam": ["vietnam war"], "submarine": ["submarine"], "ocean": ["ocean", "sea", "underwater"],
        "lgbt": ["lgbt", "gay theme", "lesbian relationship"], "strong women": ["strong woman", "female protagonist", "woman director"],
        "cooking": ["cooking", "chef", "restaurant"], "dance": ["dance", "dancing"], "politics": ["politics", "political thriller", "president"],
        "hackers": ["hacker", "computer hacker", "hacking"], "found footage": ["found footage"], "cult": ["cult"], "noir": ["film noir", "neo-noir"],
        "sex": ["erotic movie", "erotic thriller", "sexuality"], "new york": ["new york city"], "psychopath": ["psychopath", "serial killer"],
        "disturbing": ["psychological horror", "torture", "extreme violence"], "villains": ["villain", "supervillain", "anti hero"],
        "miniseries": ["miniseries"], "marvel": ["marvel cinematic universe (mcu)", "superhero"],
        "dc": ["dc extended universe (dceu)"], "true crime": ["true crime", "based on true story"],
        // TMDB has no such genres for shows; these stand in for them.
        "horror": ["horror"], "thriller": ["thriller", "suspense"], "romance": ["romance", "love"], "history": ["history", "historical drama"], "music": ["music", "musical"],
    ]

    private static let meanings: [String: Meaning] = {
        var all: [String: Meaning] = [:]
        func add(_ words: String, _ meaning: Meaning) { for word in words.split(separator: ",") { all[word.trimmingCharacters(in: .whitespaces)] = meaning } }
        // Genres.
        add("horror, scary, scarier, scariest, horrors, frightening, terrifying, spooky, creepy, scare, scares, scared, scary as hell, chilling, horrifying", .genres(["Horror"]))
        add("comedy, comedies, funny, funnier, funniest, hilarious, laugh, laughs, humor, humour, humorous, comedic, comical, goofy, silly, lighthearted, light hearted", .genres(["Comedy"]))
        add("action, action packed, explosions, fights, adrenaline", .genres(["Action"]))
        add("adventure, adventures, adventurous", .genres(["Adventure"]))
        add("animation, animated, cartoon, cartoons, pixar, claymation", .genres(["Animation"]))
        add("crime, criminal, criminals", .genres(["Crime"]))
        add("documentary, documentaries, docs, docuseries", .genres(["Documentary"]))
        add("drama, dramas, dramatic, emotional, moving", .genres(["Drama"]))
        add("family, family friendly, for kids, kids, for children, children, childrens, for the whole family, kid friendly", .genres(["Family"]))
        add("fantasy, magical, fairy tale, fairytale", .genres(["Fantasy"]))
        add("history, historical, period piece, period drama, costume drama", .genres(["History"]))
        add("musical, musicals, music, singing", .genres(["Music"]))
        add("mystery, mysteries, mysterious", .genres(["Mystery"]))
        add("romance, romantic, love story, love stories, date night, date movie, on a date, a date, first date", .genres(["Romance"]))
        add("romcom, romcoms, rom com, rom coms, romantic comedy, romantic comedies", .genres(["Romance", "Comedy"]))
        add("science fiction, sci fi, scifi, sf, futuristic", .genres(["Science Fiction"]))
        add("thriller, thrillers, thrilling, suspense, suspenseful, tense, edge of my seat, edge of your seat, gripping, intense", .genres(["Thriller"]))
        add("war, wars, war movie, military", .genres(["War"]))
        add("western, westerns, cowboy, cowboys", .genres(["Western"]))
        add("horror comedy, comedy horror, horror comedies, scary comedy", .genres(["Horror", "Comedy"]))
        // Genre and topic at once.
        add("psychological thriller, psychological thrillers", .genreAndTopic("Thriller", "psychological"))
        add("psychological horror", .genreAndTopic("Horror", "psychological"))
        add("dark comedy, black comedy, dark comedies, dark humor, dark humour", .genreAndTopic("Comedy", "dark comedy"))
        add("body horror", .genreAndTopic("Horror", "gore"))
        add("true crime", .genreAndTopic("Crime", "true crime"))
        // Without the genre, superhero films with a death in them come first.
        add("sad, sadder, saddest, tearjerker, tear jerker, make me cry, makes me cry, cry, depressing, heartbreaking, tragic", .genreAndTopic("Drama", "sad"))
        // Topics.
        for (words, topic) in [
            ("gory, gore, gorier, goriest, bloodiest, bloody, blood, blood and guts, splatter, gruesome, gross, disgusting", "gore"), ("jump scare, jump scares, jumpscares", "jump scares"),
            ("ghost, ghosts, haunted, haunted house, haunting, paranormal, supernatural", "ghosts"), ("possession, possessed, exorcism, demon, demons, demonic", "possession"),
            ("slasher, slashers", "slasher"), ("zombie, zombies", "zombies"), ("vampire, vampires", "vampires"), ("werewolf, werewolves", "werewolves"),
            ("monster, monsters, creature, creatures", "monsters"), ("witch, witches", "witches"), ("alien, aliens, ufo, ufos", "aliens"),
            ("dinosaur, dinosaurs", "dinosaurs"), ("shark, sharks", "sharks"), ("robot, robots, ai, artificial intelligence, androids", "robots"),
            ("space, outer space, astronaut, astronauts, spaceship, spaceships", "space"), ("time travel, time traveling, time travelling, time machine", "time travel"),
            ("time loop, time loops, relives the same day, reliving the same day, same day over and over, same day again, repeats the same day, stuck in a day", "time loop"),
            ("heist, heists, robbery, robberies, bank robbery, bank robbers, caper, thieves", "heist"), ("con artist, con artists, con man, scam, scammers", "con artists"),
            ("superhero, superheroes, super hero, super heroes, comic book, comic books", "superheroes"), ("spy, spies, espionage, secret agent, secret agents", "spies"),
            ("serial killer, serial killers", "serial killers"), ("detective, detectives, investigation", "detectives"), ("whodunit, whodunnit, who dunnit, murder mystery", "whodunit"),
            ("twist, twists, twisty, plot twist, plot twists, twist ending, surprise ending, unpredictable, crazy ending, shocking ending, wild ending, great ending", "plot twist"),
            ("mind bending, mindbending, mind blowing, mindfuck, trippy, confusing, surreal, weird, makes me think, make me think", "mind-bending"), ("psychological", "psychological"),
            ("feel good, feelgood, heartwarming, heart warming, wholesome, uplifting, cozy, cosy, happy, light, easy, chill, relaxing, easy going, cheer me up, inspiring, inspirational, comforting", "feel-good"),
            ("dark, darker, darkest, gritty, bleak", "dark"), ("disturbing, messed up, shocking, twisted", "disturbing"), ("bad guy, bad guys, villain, villains, bad guy wins, bad guys win, villain wins, villains win, evil wins", "villains"),
            ("miniseries, mini series, limited series", "miniseries"), ("marvel, mcu", "marvel"), ("dc, dc comics", "dc"),
            ("parody, spoof, parodies", "parody"), ("revenge, vengeance", "revenge"), ("survival, stranded, survive", "survival"), ("dystopia, dystopian", "dystopia"),
            ("end of the world, apocalypse, apocalyptic, post apocalyptic", "end of the world"), ("disaster, natural disaster, earthquake, tornado, tsunami", "disaster"),
            ("gangster, gangsters, mafia, mob, mobsters", "gangsters"), ("drugs, drug dealers, cartel, cartels", "drugs"), ("prison, prison break, jail", "prison"),
            ("courtroom, lawyer, lawyers, legal, court", "courtroom"), ("true story, true stories, based on a true story, based on true story, based on true events, real events, biopic, biopics, biography", "true story"),
            ("based on a book, based on a novel, based on books", "based on a book"), ("video game, video games, based on a video game", "video games"),
            ("sports, sport", "sports"), ("boxing, boxer", "boxing"), ("martial arts, kung fu, karate", "martial arts"), ("racing, car chase, car chases, fast cars, cars", "cars"),
            ("high school, teen, teens, teenage, teenagers", "high school"), ("coming of age, growing up", "coming of age"), ("christmas, xmas, holiday, holidays", "christmas"),
            ("halloween", "halloween"), ("wedding, weddings", "wedding"), ("road trip", "road trip"), ("dog, dogs, puppy", "dogs"), ("cat, cats", "cats"), ("animals, animal", "animals"),
            ("pirate, pirates", "pirates"), ("magic, wizard, wizards", "magic"), ("dragon, dragons", "dragons"), ("medieval, knights, knight, middle ages", "medieval"), ("samurai, samurais", "samurai"),
            ("ancient rome, gladiator, gladiators, romans", "ancient rome"), ("world war 2, world war ii, world war two, ww2, wwii, second world war", "world war ii"),
            ("world war 1, world war i, world war one, ww1, wwi, first world war", "world war i"), ("vietnam war", "vietnam"), ("submarine, submarines", "submarine"),
            ("ocean, sea, underwater", "ocean"), ("lgbt, lgbtq, gay, lesbian, queer", "lgbt"), ("strong women, strong female lead, strong woman, female lead", "strong women"),
            ("cooking, food, chef", "cooking"), ("dance, dancing", "dance"), ("politics, political, president", "politics"), ("hacker, hackers, hacking", "hackers"),
            ("found footage", "found footage"), ("cult, cults", "cult"), ("noir, film noir, neo noir", "noir"), ("sexy, erotic, steamy", "sex"), ("new york, nyc, new york city", "new york"),
            ("psychopath, psychopaths, psycho", "psychopath"),
        ] { add(words, .topic(topic)) }
        // Movies or shows.
        add("movie, movies, film, films, flick, flicks, motion picture", .kind(.movie))
        add("show, shows, series, tv, tv show, tv shows, tv series, television, binge, to binge", .kind(.tv))
        add("sitcom, sitcoms", .show("Comedy"))
        // Languages and countries.
        for (words, code) in [("korean, korea, south korean", "ko"), ("japanese, japan", "ja"), ("french, france", "fr"), ("spanish, spain, mexican", "es"), ("german, germany", "de"),
                              ("italian, italy", "it"), ("hindi, indian, india, bollywood", "hi"), ("chinese, china, mandarin", "zh"), ("cantonese, hong kong", "cn"),
                              ("persian, iranian, iran, farsi", "fa"), ("turkish, turkey", "tr"), ("arabic, egyptian", "ar"), ("russian, russia", "ru"), ("portuguese, brazilian, brazil", "pt"),
                              ("danish, denmark", "da"), ("swedish, sweden", "sv"), ("norwegian, norway", "no"), ("finnish, finland", "fi"), ("polish, poland", "pl"), ("thai, thailand", "th"),
                              ("dutch", "nl"), ("hebrew, israeli", "he"), ("greek", "el"), ("tamil", "ta"), ("telugu", "te"), ("indonesian", "id"), ("ukrainian", "uk"), ("english, american", "en"),
                              ("foreign, international, foreign language", "ko|ja|fr|es|de|it|hi|zh|cn|fa|tr|da|sv|no|pl|th|pt|ru")] { add(words, .language(code)) }
        add("anime, animes", .styled("ja", "Animation", nil))
        add("k drama, k dramas, kdrama, kdramas", .styled("ko", "Drama", .tv))
        add("telenovela, telenovelas", .styled("es", "Drama", .tv))
        // How good, how old, how long.
        add("good, great, nice, solid, decent, quality, really good, very good", .rated(6.5))
        add("excellent, amazing, awesome, fantastic, incredible, brilliant, acclaimed, critically acclaimed, highly rated, well rated, award winning, oscar winning, oscar", .rated(7.5))
        add("best, top rated, top, greatest, masterpiece, masterpieces, must see, must watch, of all time", .best)
        add("underrated, hidden gem, hidden gems, overlooked, lesser known, not well known, obscure, never heard of", .hiddenGem)
        add("bad, terrible, worst, awful, so bad its good, trashy", .bad)
        add("recent, new, recently, modern, newer, recent years", .recent)
        add("newest, latest, just released, most recent", .newest)
        add("old, classic, classics, older, vintage, black and white, old school", .old)
        add("popular, trending, famous, well known, blockbuster, blockbusters, hit, hits, big", .popular)
        add("short, quick, not long, shorter", .short)
        add("long, epic, three hour, longer", .long)
        // Phrases that say nothing about the title, and would be read as something else word by word.
        add("show me, find me, get me, give me, a lot of, lots of, kind of, sort of, type of, in the mood for, feel like, feeling like, i like, id like, i would like, looking for, to watch, on netflix, on hulu, on prime, on disney plus, on hbo, new to me, i love, after a long day, a long day, long day, long week, long weekend, hard day, rough day, bad day, good day, after work, before bed, rainy day, all day", .nothing)
        return all
    }()

    static let fillers: Set<String> = Set("""
        after before during while a an the and but i im id ill me my mine we us our you your need want wanna wants like love watch watching see seeing find show give get recommend \
        recommendation recommendations suggest suggestion suggestions please thanks thank tonight today now something anything some any one ones that which who whose \
        what whats is are was were be been being has have having had do does can could would should with under over about based set where when there their it its this these \
        those for to in into on at by from of or as if so too very really super pretty quite kind sort type stuff thing things full lots lot bit little also just \
        maybe both either mood feel feeling feels looking look looks search searching let lets go going know tell hey hi arcana both much more most \
        many friends friend girlfriend boyfriend wife husband partner parents mom dad weekend night evening afternoon starring featuring stars directed director \
        actor actress involving involves features contains containing made make makes people person someone guy man woman overly absolutely think thought title titles \
        still ever even than then other another same own out up bored book books novel novels better ever best first his her him she he they them am dont netflix hulu
        """.split(separator: " ").map(String.init))
}
