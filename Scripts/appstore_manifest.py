"""The App Store shot list read by appstore_listing.py: which capture goes under which caption, per device size.

Capture names are the files Scripts/mobile-screenshots writes, or a simctl launch with the same demo arguments.
Sizes are Apple's accepted screenshot and creative asset sizes (see AppStore/metadata.md for the sources).
"""

P = "iphone-17-pro-max-"
IPHONE = [
    {"slug": "spaces", "family": "phone", "captures": [P + "start-portrait.png"], "crest": True,
     "headline": ["A space for", "each part of life."],
     "sub": ["Favorites, pinned tabs and folders,", "each space in a color of its own."]},
    {"slug": "swipe-tabs", "family": "phone", "captures": [P + "s-page-portrait.png"],
     "headline": ["Swipe between", "your tabs."],
     "sub": ["Slide the address bar sideways to change tab.", "Swipe up to see them all."]},
    {"slug": "tab-overview", "family": "phone", "captures": [P + "f-tabs-portrait.png"],
     "headline": ["Every tab,", "at a glance."],
     "sub": ["The overview keeps each space's tabs,", "favorites and folders on one page."]},
    {"slug": "command-bar", "family": "phone", "captures": [P + "f-command-portrait.png"],
     "headline": ["One field", "for everything."],
     "sub": ["Open tabs rank first, so you switch to a page", "instead of opening it twice."]},
    {"slug": "reader", "family": "phone", "captures": [P + "s-reader-portrait.png"],
     "headline": ["Just the", "words."],
     "sub": ["Reader lays the article out cleanly", "and can read it aloud."]},
    {"slug": "landscape", "family": "phone", "captures": [P + "s-page-landscape.png"], "landscape": True,
     "headline": ["More page in landscape."],
     "sub": ["The controls tuck in beside the camera, out of the page's way."]},
    {"slug": "spaces-trio", "family": "phone", "landscape": True,
     "captures": [P + "start-portrait.png", P + "f-tabs-portrait.png", P + "f-start3-portrait.png"],
     "headline": ["Personal. Reading. Travel."],
     "sub": ["Swipe from one space to the next."]},
    {"slug": "private", "family": "phone", "captures": [P + "page-portrait.png"],
     "headline": ["No account.", "No telemetry."],
     "sub": ["Your tabs stay on your device. Turn on sync", "and they travel through your own iCloud."]},
]

A = "ipad-pro-13-"
IPAD = [
    {"slug": "docked-sidebar", "family": "pad", "captures": [A + "l-page-landscape.png"], "landscape": True, "crest": True,
     "headline": ["The sidebar docks beside the page."],
     "sub": ["Spaces, favorites, folders and tabs, always one tap away."]},
    {"slug": "full-page", "family": "pad", "captures": [A + "l-collapsed-landscape.png"], "landscape": True,
     "headline": ["Or give the page everything."],
     "sub": ["Collapse the sidebar and the page takes the whole screen."]},
    {"slug": "tab-overview", "family": "pad", "captures": [A + "l-tabs-landscape.png"], "landscape": True,
     "headline": ["Every tab, at a glance."],
     "sub": ["Each space keeps its own tabs, favorites and color."]},
    {"slug": "command-bar", "family": "pad", "captures": [A + "l-command-landscape.png"], "landscape": True,
     "headline": ["One field for everything."],
     "sub": ["Open tabs rank first, so you switch to a page instead of opening it twice."]},
    {"slug": "reader", "family": "pad", "captures": [A + "f-reader-portrait.png"],
     "headline": ["Just the words."],
     "sub": ["Reader lays the article out cleanly, with a summary", "written on your device, and can read it aloud."]},
    {"slug": "spaces", "family": "pad", "captures": [A + "f-page-portrait.png"],
     "headline": ["A space for", "each part of life."],
     "sub": ["Favorites, pinned tabs and folders,", "each space in a color of its own."]},
]

D = "iphone-duo-"
DUO = [
    {"slug": "outer-page", "family": "duo", "captures": [D + "u0-page-portrait-outer.png"], "crest": True,
     "headline": ["Made for the", "outer screen."],
     "sub": ["Pages are fitted around the camera,", "not hidden behind it."]},
    {"slug": "outer-landscape", "family": "duo", "captures": [D + "f-page-landscape-outer.png"], "landscape": True,
     "headline": ["Turn it sideways."],
     "sub": ["The controls line up along the camera's edge and the page takes the rest."]},
    {"slug": "outer-spaces", "family": "duo", "captures": [D + "f-start-portrait-outer.png"],
     "headline": ["A space for", "each part of life."],
     "sub": ["Favorites, pinned tabs and folders,", "each space in a color of its own."]},
    {"slug": "outer-tab-overview", "family": "duo", "captures": [D + "f-tabs-portrait-outer.png"],
     "headline": ["Every tab,", "at a glance."],
     "sub": ["The space switcher runs", "down the camera's side."]},
    {"slug": "outer-reader", "family": "duo", "captures": [D + "f-reader-portrait-outer.png"],
     "headline": ["Just the", "words."],
     "sub": ["Reader lays the article out cleanly", "and can read it aloud."]},
]

# folder, {label: portrait size}, shots
SETS = [
    ("iphone", {"6.9-inch": (1320, 2868), "6.3-inch": (1206, 2622)}, IPHONE),
    ("ipad", {"13-inch": (2064, 2752)}, IPAD),
    ("iphone-duo", {"outer": (1398, 2034)}, DUO),
]

LINE = "A browser built around spaces."
# captures: (file, bezel family, centre x, centre y, height) as fractions of the canvas; they sit outside the safe area,
# where the store may crop them.
ART = [
    {"path": "creative/product-page-header-3840x1646.png", "size": (3840, 1646), "safe": (1097, 493, 1646, 661), "line": LINE,
     "captures": [(P + "start-portrait.png", "phone", 0.146, 0.5, 0.80), (A + "l-page-landscape.png", "pad", 0.836, 0.5, 0.56)]},
    {"path": "creative/search-results-3840x2560.png", "size": (3840, 2560), "safe": (836, 765, 2168, 1030), "line": LINE,
     "planet_scale": 0.17,
     "captures": [(P + "start-portrait.png", "phone", 0.112, 0.5, 0.60), (P + "f-tabs-portrait.png", "phone", 0.888, 0.5, 0.60)]},
    {"path": "creative/universal-5244x2950.png", "size": (5244, 2950), "safe": (1921, 660, 1402, 962), "line": LINE,
     "captures": [(P + "start-portrait.png", "phone", 0.215, 0.5, 0.70), (A + "l-page-landscape.png", "pad", 0.818, 0.5, 0.46)]},
]
