/// The names offered for an LZ (birds) and a PZ (trees): the web's `LZDictionary.js`, word for word.
public enum LzCardNames {
    public static let birds = [
        "ALBATROSS", "AUK", "AVOCET", "BITTERN", "BLACKBIRD", "BLUEBIRD", "BOBWHITE", "BUSTARD", "BUZZARD", "CANARY", "CARACARA",
        "CARDINAL", "CASSOWARY", "CHICKADEE", "COCKATOO", "CONDOR", "CORMORANT", "CRANE", "CROW", "CUCKOO", "CURLEW", "DOVE", "DUCK",
        "EAGLE", "EGRET", "EMU", "FALCON", "FINCH", "FLAMINGO", "FRIGATEBIRD", "GANNET", "GOOSE", "GOSHAWK", "GRACKLE", "GREBE",
        "GROUSE", "GULL", "HARRIER", "HAWK", "HERON", "HORNBILL", "HUMMINGBIRD", "IBIS", "JAY", "JUNCO", "KESTREL", "KILLDEER",
        "KINGFISHER", "KITE", "KIWI", "KOOKABURRA", "LAPWING", "LARK", "LOON", "LYREBIRD", "MACAW", "MAGPIE", "MALLARD", "MARTIN",
        "MERLIN", "MOCKINGBIRD", "NIGHTHAWK", "NIGHTINGALE", "NUTCRACKER", "NUTHATCH", "ORIOLE", "OSPREY", "OSTRICH", "OWL", "PARROT",
        "PARTRIDGE", "PEACOCK", "PELICAN", "PENGUIN", "PEREGRINE", "PETREL", "PHEASANT", "PIGEON", "PINTAIL", "PLOVER", "PTARMIGAN",
        "PUFFIN", "QUAIL", "QUETZAL", "RAIL", "RAVEN", "ROADRUNNER", "ROBIN", "ROOK", "SANDPIPER", "SHRIKE", "SKUA", "SNIPE",
        "SPARROW", "SPOONBILL", "STARLING", "STORK", "SWALLOW", "SWAN", "SWIFT", "TANAGER", "TEAL", "TERN", "THRASHER", "THRUSH",
        "TOUCAN", "TURKEY", "VIREO", "VULTURE", "WARBLER", "WAXWING", "WHIPPOORWILL", "WOODPECKER", "WREN",
    ]

    public static let trees = [
        "ACACIA", "ALDER", "ALMOND", "APPLE", "APRICOT", "ARBORVITAE", "ASH", "ASPEN", "BALSAM", "BAMBOO", "BANYAN", "BAOBAB",
        "BASSWOOD", "BEECH", "BIRCH", "BOXELDER", "BUCKEYE", "BUCKTHORN", "BUTTERNUT", "BUTTONWOOD", "CACAO", "CATALPA", "CEDAR",
        "CHERRY", "CHESTNUT", "CINNAMON", "COTTONWOOD", "CRABAPPLE", "CYPRESS", "DATE", "DOGWOOD", "EBONY", "ELDERBERRY", "ELM",
        "EUCALYPTUS", "FIG", "FIR", "GINKGO", "GUAVA", "GUM", "HACKBERRY", "HAWTHORN", "HAZEL", "HEMLOCK", "HICKORY", "HOLLY",
        "HORNBEAM", "IRONWOOD", "JACARANDA", "JOSHUA", "JUNIPER", "KAPOK", "KOA", "LARCH", "LINDEN", "LOCUST", "MACADAMIA", "MADRONE",
        "MAGNOLIA", "MAHOGANY", "MANGROVE", "MAPLE", "MESQUITE", "MIMOSA", "MULBERRY", "MYRTLE", "OAK", "OLIVE", "OSAGE", "PALM",
        "PAPAYA", "PEACH", "PEAR", "PECAN", "PERSIMMON", "PINE", "PLUM", "POMEGRANATE", "POPLAR", "QUINCE", "REDBUD", "REDWOOD",
        "ROWAN", "RUBBER", "SANDALWOOD", "SASSAFRAS", "SEQUOIA", "SOURWOOD", "SPRUCE", "SUMAC", "SWEETGUM", "SYCAMORE", "TAMARACK",
        "TAMARIND", "TEAK", "TUPELO", "WALNUT", "WILLOW", "YEW", "ZELKOVA",
    ]

    /// Those of the kind `label` names that hold `typed`, the ones that begin with it first; all of them, in order, with nothing typed.
    public static func suggestions(_ label: String, _ typed: String) -> [String] {
        let list = label == "PZ" ? trees : birds
        let query = typed.uppercased()
        if query.isEmpty { return list }
        return list.filter { $0.contains(query) }.sorted { a, b in
            let (first, second) = (a.hasPrefix(query), b.hasPrefix(query))
            return first == second ? a < b : first
        }
    }
}
