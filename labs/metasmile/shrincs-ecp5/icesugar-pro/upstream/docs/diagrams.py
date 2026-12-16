#!/usr/bin/env python3
"""
Draws the pictures of rtl/README.md into docs/img/*.svg.

    python3 docs/diagrams.py            # rewrite them
    python3 docs/diagrams.py --check    # exit 1 if any is not what this would write

The pictures are drawn by this script, not by hand, so that they change
with the circuit: in the pictures of the circuit a box is a module in
rtl/, and an arrow is a stream between two of them (ROUTES below is
rtl/signer.v's "the routes"). Plain SVG, text in ASCII only.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "img")

INK, FAINT, PAPER = "#1b1f24", "#b8bec6", "#ffffff"
NODE, PIECE, HASH, CTRL, SECRET = "#1f5fbf", "#1e8a4c", "#6b7280", "#a15c00", "#8a1f3c"
FILL = {"box": "#f4f6f8", "mem": "#fff7e0", "out": "#ffffff", "engine": "#eef0f3", "ctl": "#fdf1e3", "sig": "#e9f6ee",
        "blue": "#e6eefb", "secret": "#fbe9ee"}


class Svg:
    def __init__(self, w, h):
        self.w, self.h, self.parts = w, h, []

    def text(self, x, y, s, size=13, anchor="start", color=INK, bold=False):
        style = f'font-family="Helvetica, Arial, sans-serif" font-size="{size}" text-anchor="{anchor}" fill="{color}"'
        if bold:
            style += ' font-weight="bold"'
        s = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        self.parts.append(f'<text x="{x}" y="{y}" {style}>{s}</text>')

    def rect(self, x, y, w, h, fill=PAPER, stroke=INK, rx=4, width=1.5, dashed=False):
        dash = ' stroke-dasharray="6 4"' if dashed else ""
        self.parts.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" '
                          f'stroke="{stroke}" stroke-width="{width}"{dash}/>')

    def circle(self, x, y, r, fill=PAPER, stroke=INK, width=1.5):
        self.parts.append(f'<circle cx="{x}" cy="{y}" r="{r}" fill="{fill}" stroke="{stroke}" stroke-width="{width}"/>')

    def line(self, x1, y1, x2, y2, color=INK, width=1.5, dashed=False):
        dash = ' stroke-dasharray="5 4"' if dashed else ""
        self.parts.append(f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{color}" stroke-width="{width}"{dash}/>')

    def poly(self, pts, fill=PAPER, stroke=INK, width=1.5):
        d = " ".join(f"{x},{y}" for x, y in pts)
        self.parts.append(f'<polygon points="{d}" fill="{fill}" stroke="{stroke}" stroke-width="{width}"/>')

    def box(self, x, y, w, h, title, lines=(), kind="box", dashed=False, faint=False, badges=""):
        stroke = FAINT if faint else INK
        self.rect(x, y, w, h, FILL[kind], stroke, rx=6, dashed=dashed)
        ink = FAINT if faint else INK
        self.text(x + w / 2, y + 20, title, 13, "middle", ink, bold=True)
        for i, line in enumerate(lines):
            self.text(x + w / 2, y + 38 + 15 * i, line, 11, "middle", ink)
        # badges: H uses the hash engine, S sends pieces of the signature
        bx = x + w - 6
        for b in reversed(badges):
            col = HASH if b == "H" else PIECE
            bx -= 18
            self.parts.append(f'<rect x="{bx}" y="{y + h - 20}" width="16" height="16" rx="3" fill="{FAINT if faint else col}"/>')
            self.text(bx + 8, y + h - 8, b, 11, "middle", PAPER, bold=True)

    def arrow(self, pts, color=NODE, label=None, at=None, width=2, faint=False, dashed=False, num=None, both=False):
        col = FAINT if faint else color
        mid = f"a{len(self.parts)}"
        self.parts.append(f'<defs><marker id="{mid}" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" '
                          f'orient="auto-start-reverse"><path d="M0,0 L10,5 L0,10 z" fill="{col}"/></marker></defs>')
        d = " ".join(f"{x},{y}" for x, y in pts)
        dash = ' stroke-dasharray="5 4"' if dashed else ""
        start = f' marker-start="url(#{mid})"' if both else ""
        self.parts.append(f'<polyline points="{d}" fill="none" stroke="{col}" stroke-width="{1.2 if faint else width}"'
                          f'{dash} marker-end="url(#{mid})"{start}/>')
        if label and not faint:
            lx, ly = at if at else ((pts[0][0] + pts[1][0]) / 2, pts[0][1] - 6)
            for i, line in enumerate(label.split("\n")):
                self.text(lx, ly + 13 * i, line, 11, "start", col)
        if num is not None and not faint:
            nx, ny = pts[0]
            self.parts.append(f'<circle cx="{nx}" cy="{ny}" r="9" fill="{col}"/>')
            self.text(nx, ny + 4, str(num), 11, "middle", PAPER, bold=True)

    def dot(self, x, y, color=NODE):
        self.parts.append(f'<circle cx="{x}" cy="{y}" r="3.5" fill="{color}"/>')

    def render(self):
        return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.w} {self.h}" width="{self.w}" height="{self.h}">\n'
                f'<rect width="{self.w}" height="{self.h}" fill="{PAPER}"/>\n' + "\n".join(self.parts) + "\n</svg>\n")


# =================================================================================================
# The scheme
# =================================================================================================

def chains():
    """A one-time key: chains, digits, what a signature has of them."""
    s = Svg(1110, 428)
    s.text(40, 24, "A one-time key signing 16 bytes: one chain for each of their 32 digits", 15, bold=True)
    x0, dx = 250, 38
    rows = [("chain 0", 3), ("chain 1", 15), ("chain 2", 0), None, ("chain 31", 9)]
    s.text(x0 + 7.5 * dx, 46, "each value is the hash of the one before (and of an address: which key, which chain, which step)",
           11, "middle", HASH)
    s.text(x0, 66, "secret", 11, "middle", SECRET)
    s.text(x0 + 15 * dx, 66, "top", 11, "middle")
    for j in (1, 5, 10, 14):
        s.text(x0 + j * dx, 66, f"{j}", 10, "middle", HASH)
    y = 92
    for row in rows:
        if row is None:
            s.text(x0 + 7.5 * dx, y + 4, ". . .   28 more chains   . . .", 12, "middle", HASH)
            y += 34
            continue
        name, digit = row
        s.text(40, y + 4, name, 12, bold=True)
        s.text(110, y + 4, f"its digit is {digit}", 11)
        for j in range(16):
            x = x0 + j * dx
            if j < 15:
                s.arrow([(x + 10, y), (x + dx - 10, y)], HASH if j >= digit else SECRET, width=1.2)
            if j < digit:
                s.circle(x, y, 8, FILL["secret"], SECRET)
            elif j == digit:
                s.circle(x, y, 9, PIECE, PIECE)
            else:
                s.circle(x, y, 8, PAPER, HASH)
        s.arrow([(x0 + 15 * dx + 10, y), (905, y)], HASH, width=1.2)
        y += 44
    s.box(905, 76, 165, 190, "one hash", ["of all the tops,", "side by side", "", "= the LEAF", "", "16 bytes: the public", "half of this key"], "blue")
    ly = 306
    s.circle(52, ly, 8, FILL["secret"], SECRET)
    s.text(70, ly + 4, "never leaves the signer: a value before the digit's would let someone sign a smaller digit", 11)
    s.circle(52, ly + 26, 9, PIECE, PIECE)
    s.text(70, ly + 30, "in the signature: the chain's value after as many steps as its digit says", 11)
    s.circle(52, ly + 52, 8, PAPER, HASH)
    s.text(70, ly + 56, "anyone can compute these: the verifier hashes each signature value the rest of the way, hashes the tops,"
           " and must arrive at the leaf", 11)
    s.text(40, ly + 86, "The 16 bytes are never the message: stateful, they are ground until the digits add up to 240; stateless, three more"
           " chains carry 480 minus the sum (so 35 chains).", 11)
    s.text(40, ly + 104, "To make the leaf every chain is run to its top: 32 secrets, 480 steps, 9 compressions for the tops, 521."
           " This circuit does that when it signs too, so that it can check its own signature.", 11)
    return "chains", s.render()


def _node(s, cx, cy, label, kind, w=64, h=28):
    fill, stroke, ink = {"plain": (PAPER, HASH, HASH), "leaf": (NODE, NODE, PAPER), "beside": (PIECE, PIECE, PAPER),
                         "path": (FILL["blue"], NODE, NODE), "root": (INK, INK, PAPER)}[kind]
    s.rect(cx - w / 2, cy - h / 2, w, h, fill, stroke)
    s.text(cx, cy + 4, label, 11, "middle", ink, bold=(kind != "plain"))


def tree():
    """A balanced tree and the path of one leaf."""
    s = Svg(1110, 380)
    s.text(40, 24, "A tree: many leaves, one root; and what proves that one leaf belongs to it", 15, bold=True)
    h = 28
    ys = [300, 220, 140, 60]
    pick = 5
    xs = {0: [90 + 90 * i for i in range(8)]}
    for lvl in range(1, 4):
        xs[lvl] = [(xs[lvl - 1][2 * i] + xs[lvl - 1][2 * i + 1]) / 2 for i in range(len(xs[lvl - 1]) // 2)]
    for lvl in range(3):
        for i, x in enumerate(xs[lvl]):
            on = (i >> 1) == (pick >> (lvl + 1))        # both children of a node on the path feed it
            s.line(x, ys[lvl] - h / 2, xs[lvl + 1][i // 2], ys[lvl + 1] + h / 2, NODE if on else FAINT, 2 if on else 1.2)
    for lvl in range(4):
        for i, x in enumerate(xs[lvl]):
            if lvl == 3:
                kind, label = "root", "root"
            elif i == (pick >> lvl):
                kind, label = ("leaf", f"leaf {i}") if lvl == 0 else ("path", "join")
            elif i == ((pick >> lvl) ^ 1):
                kind, label = "beside", (f"leaf {i}" if lvl == 0 else f"node {i}")
            else:
                kind, label = "plain", (f"leaf {i}" if lvl == 0 else f"node {i}")
            _node(s, x, ys[lvl], label, kind)
    for lvl, name in enumerate(("level 0: the leaves", "level 1", "level 2", "level 3")):
        s.text(790, ys[lvl] + 4, name, 11, color=HASH)
    x = 920
    s.rect(x, 96, 20, 16, NODE, NODE)
    s.text(x + 28, 108, "the leaf in question", 11)
    s.rect(x, 124, 20, 16, PIECE, PIECE)
    s.text(x + 28, 136, "in the signature: the node", 11)
    s.text(x + 28, 150, "beside the path, at each level", 11)
    s.rect(x, 166, 20, 16, FILL["blue"], NODE)
    s.text(x + 28, 178, "what the verifier computes:", 11)
    s.text(x + 28, 192, "the two below it, joined", 11)
    s.rect(x, 208, 20, 16, INK, INK)
    s.text(x + 28, 220, "must come out as the root", 11)
    s.text(40, 352, "A join is one hash of two neighbouring nodes (and of an address: which tree, which level, which number there)."
           " A tree of 2^h leaves costs 2^h - 1 joins,", 11)
    s.text(40, 366, "and a leaf's proof is h nodes of 16 bytes.", 11)
    return "tree", s.render()


def spine():
    """The stateful tree: unbalanced."""
    s = Svg(1110, 410)
    s.text(40, 24, "The stateful tree is a spine: one one-time key hangs off at every depth", 15, bold=True)
    h = 28
    # spine nodes go down to the left, leaves hang to the right
    sx = [470, 400, 330, 260, 190]
    sy = [60, 120, 180, 240, 350]
    kinds_spine = ["root", "path", "path", "beside", "plain"]
    names_spine = ["root", "spine 1", "spine 2", "spine 3", "bottom leaf"]
    kinds_leaf = [None, "beside", "beside", "leaf", "plain"]
    for k in range(4):                           # spine k+1 up to spine k
        on = k < 3
        s.line(sx[k], sy[k] + h / 2, sx[k + 1], sy[k + 1] - h / 2, NODE if on else FAINT, 2 if on else 1.2, dashed=(k == 3))
    for k in range(1, 5):                        # leaf k up to spine k-1
        lx_, ly_ = sx[k - 1] + 140, sy[k]
        on = k <= 3
        s.line(sx[k - 1], sy[k - 1] + h / 2, lx_, ly_ - h / 2, NODE if on else FAINT, 2 if on else 1.2, dashed=(k == 4))
        _node(s, lx_, ly_, f"leaf {k}" if k < 4 else "leaf D", kinds_leaf[k], w=78)
        note = {1: "signs signature 0", 2: "signature 1", 3: "signature 2  (the example)",
                4: "signature D - 1.  Signature D, the last, uses the bottom leaf."}[k]
        s.text(lx_ + 52, ly_ + 4, note, 11, color=HASH)
    for k in range(5):
        _node(s, sx[k], sy[k], names_spine[k], kinds_spine[k], w=78)
    s.text(sx[3] - 80, 300, ". . .", 14, "middle", HASH)
    for k, y in ((1, 124), (2, 184), (3, 244)):
        s.text(40, y, f"depth {k}", 11, color=HASH)
    s.text(40, 354, "depth D", 11, color=HASH)
    x = 810
    s.rect(x, 96, 20, 16, NODE, NODE)
    s.text(x + 28, 108, "signature 2's one-time key (its leaf)", 11)
    s.rect(x, 124, 20, 16, PIECE, PIECE)
    s.text(x + 28, 136, "in the signature: the spine node beside it,", 11)
    s.text(x + 28, 150, "then the leaves above, going up", 11)
    s.rect(x, 166, 20, 16, FILL["blue"], NODE)
    s.text(x + 28, 178, "what is computed from them", 11)
    s.text(x + 28, 206, "The first signatures hang near the root,", 11)
    s.text(x + 28, 220, "so their proofs are short: signature q", 11)
    s.text(x + 28, 234, "carries q + 1 nodes of 16 bytes", 11)
    s.text(x + 28, 248, "(the very last, like the one before it, D).", 11)
    s.text(40, 392, "Every node here depends on the key alone, so all of them are computed once (`prepare`) and kept in a memory;"
           " signing only reads them.", 11)
    return "spine", s.render()


def tower():
    """The stateless path: few-time trees under five layers of one-time-key trees."""
    s = Svg(1110, 420)
    s.text(40, 24, "A stateless signature: a few-time signature of the message, under five layers of one-time keys", 15, bold=True)
    s.box(40, 80, 150, 80, "the digest", ["of the message picks", "every leaf used here"], "blue")
    # ten few-time trees
    fx, fy = 250, 70
    for i in range(4):
        x = fx + 16 * i
        y = fy + 12 * i
        s.poly([(x + 50, y), (x, y + 80), (x + 100, y + 80)], PAPER if i < 3 else FILL["box"], HASH)
    s.circle(fx + 48 + 62, fy + 36 + 80, 6, PIECE, PIECE)
    s.text(fx + 70, fy + 150, "10 few-time trees", 12, "middle", bold=True)
    s.text(fx + 70, fy + 165, "8,192 leaves each", 11, "middle")
    s.text(fx + 70, fy + 182, "one leaf picked in each:", 11, "middle")
    s.text(fx + 70, fy + 196, "its secret and the 13 nodes", 11, "middle", PIECE)
    s.text(fx + 70, fy + 210, "beside its path are in", 11, "middle", PIECE)
    s.text(fx + 70, fy + 224, "the signature", 11, "middle", PIECE)
    s.arrow([(190, 120), (248, 120)], CTRL, dashed=True)
    # five layers
    tx0, tw, gap = 500, 90, 28
    base, apex = 250, 150
    s.arrow([(fx + 98, fy + 36), (455, fy + 36), (455, base + 26), (tx0 + 30, base + 26), (tx0 + 30, base + 8)], NODE,
            "the ten roots, hashed:\n16 bytes to sign", (360, fy + 6))
    for layer in range(5):
        x = tx0 + layer * (tw + gap)
        s.poly([(x + tw / 2, apex), (x, base), (x + tw, base)], PAPER, HASH)
        s.circle(x + 30, base, 7, NODE, NODE)
        s.text(x + tw / 2, base - 30, f"layer {layer}", 11, "middle", bold=True)
        s.text(x + tw / 2, base - 16, "512 keys", 10, "middle", HASH)
        if layer < 4:
            nx = x + tw + gap + 30
            s.arrow([(x + tw / 2, apex), (x + tw / 2, apex - 26), (x + tw + gap / 2, apex - 26), (x + tw + gap / 2, base + 26),
                     (nx, base + 26), (nx, base + 8)], NODE)
        else:
            s.arrow([(x + tw / 2, apex), (x + tw / 2, apex - 40)], NODE)
            s.rect(x + tw / 2 - 75, apex - 68, 150, 28, INK, INK)
            s.text(x + tw / 2, apex - 50, "the key's stateless root", 11, "middle", PAPER, bold=True)
    s.text(tx0 + 4, apex - 34, "a tree's root = 16 bytes to sign, for the next layer", 11, color=NODE)
    s.circle(tx0 + 6, base + 62, 7, NODE, NODE)
    s.text(tx0 + 20, base + 60, "the one one-time key of the tree that signs: its 35 chain values", 11)
    s.text(tx0 + 20, base + 74, "and the 9 nodes beside its path are in the signature", 11)
    s.text(40, 352, "Which few-time leaves, which tree at each layer and which key in it: all picked by the digest, so by the message."
           " What each of them IS depends on the key alone.", 11)
    s.text(40, 370, "This circuit keeps nothing between stateless signatures: every tree on the way is computed again, whole, each time:"
           " 1.7 million compressions.", 11)
    s.text(40, 388, "The top tree (layer 4) is the same for every message, and its root is in the public key. Below it there are 2^9 trees"
           " at layer 3, 2^18, 2^27, and 2^36 at layer 0.", 11)
    return "tower", s.render()


def layout():
    """Where the bytes of the two signatures stand, and which box sends them."""
    s = Svg(1110, 320)
    s.text(40, 24, "The two signatures, and the box each piece comes from", 15, bold=True)

    def bar(y, segs, total):
        x = 40
        for wpx, title, sub, who, col in segs:
            s.rect(x, y, wpx, 44, col, INK, rx=0, width=1.2)
            s.text(x + wpx / 2, y + 18, title, 11, "middle", bold=True)
            s.text(x + wpx / 2, y + 34, sub, 10, "middle")
            s.text(x + wpx / 2, y + 60, who, 10, "middle", HASH)
            x += wpx
        s.text(x + 12, y + 26, total, 11, color=HASH)

    s.text(40, 62, "stateful, signature number q", 12, bold=True)
    bar(74, [(70, "height", "1", "", FILL["box"]), (110, "randomizer", "16", "these four: MESSAGE HASH", FILL["box"]),
             (84, "leaf index", "1 .. 8", "", FILL["box"]), (108, "grinding nonce", "2", "", FILL["box"]),
             (300, "32 chain values", "32 x 16 = 512", "CHAINS", FILL["blue"]),
             (250, "q + 1 nodes beside the path", "16 each (the last signature: D)", "SPINE", FILL["sig"])],
        "548 bytes (q = 0) to 4,619")
    s.text(40, 182, "stateless", 12, bold=True)
    bar(194, [(70, "mark", "1", "", FILL["box"]), (110, "randomizer", "16", "these two: MESSAGE HASH", FILL["box"]),
              (90, "a secret", "16", "CHAINS", FILL["mem"]), (150, "13 nodes", "13 x 16 = 208", "TREE", FILL["sig"]),
              (40, "...", "", "", PAPER),
              (190, "35 chain values", "35 x 16 = 560", "CHAINS", FILL["blue"]),
              (130, "9 nodes", "9 x 16 = 144", "TREE", FILL["sig"]), (40, "...", "", "", PAPER)],
        "5,777 bytes")
    s.line(220, 272, 500, 272, HASH, 1.2)
    s.text(360, 288, "ten times: one for each few-time tree", 11, "middle", HASH)
    s.line(500, 278, 860, 278, HASH, 1.2)
    s.text(680, 294, "five times: one for each layer", 11, "middle", HASH)
    return "layout", s.render()


# =================================================================================================
# The circuit: the top picture, and the same picture with one operation's routes picked out
# =================================================================================================
# The routes of rtl/signer.v: name -> (points, label, where the label goes, colour, dashed, two-headed)
ROUTES = {
    "load":      ([(1058, 310), (1058, 530)], "the key's start state\nand its seed", (940, 486), CTRL, True, False),
    "words":     ([(930, 310), (930, 470), (125, 470), (125, 280)], "key and message words; its results back",
                  (150, 464), HASH, False, True),
    "picks":     ([(80, 180), (80, 68)], "CONTROL asks for bits of the digest:\nwhat it picks", (88, 118), CTRL, True, True),
    "tosign":    ([(210, 230), (330, 230)], "16 bytes to sign\n(found by grinding)", (216, 192), NODE, False, False),
    "leaf_tree": ([(530, 200), (585, 200), (585, 160), (640, 160)], "leaves", (540, 193), NODE, False, False),
    "root_back": ([(730, 110), (730, 92), (430, 92), (430, 170)], "root: kept (a few-time tree's), or the 16 bytes to sign next (a layer's)",
                  (440, 85), NODE, False, False),
    "leaf_spine": ([(530, 260), (585, 260), (585, 380), (640, 380)], "leaf", (592, 373), NODE, False, False),
    "root_tkey": ([(820, 160), (990, 160), (990, 200)], "root", (835, 153), NODE, False, False),
    "root_skey": ([(820, 380), (880, 380), (880, 280), (910, 280)], "root", (830, 398), NODE, False, False),
    # pieces of the signature
    "sig_msg":    ([(100, 280), (100, 530)], "randomizer,\ngrinding nonce", (108, 500), PIECE, False, False),
    "sig_chains": ([(400, 290), (400, 530)], "chain values;\na few-time secret", (310, 500), PIECE, False, False),
    "sig_tree":   ([(665, 210), (665, 300), (470, 300), (470, 530)], "nodes beside\nthe path", (476, 320), PIECE, False, False),
    "sig_spine":  ([(700, 430), (700, 500), (520, 500), (520, 530)], "nodes beside the path", (528, 494), PIECE, False, False),
}
BOXES = {
    "control": (40, 20, 1030, 46, "CONTROL", ["the order of the work, and the one copy of where it is: which layer, tree, key, leaf"], "ctl", ""),
    "msg":     (40, 180, 170, 100, "MESSAGE HASH", ["randomizer, digest,", "grinding: from the", "message to what is signed"], "box", "H"),
    "chains":  (330, 170, 200, 120, "CHAINS", ["hash chains, side by side:", "a one-time key (its leaf, and", "16 bytes signed with it);", "a few-time tree's leaves"], "box", "H"),
    "tree":    (640, 110, 180, 100, "TREE", ["leaves folded to a root;", "the nodes beside", "one leaf's path"], "box", "H"),
    "spine":   (640, 330, 180, 100, "SPINE", ["the stateful tree:", "built and kept;", "a leaf's path folded"], "box", "H"),
    "key":     (910, 200, 160, 110, "KEY PORT", ["a root in: checked", "against the key's,", "or kept as the key's"], "box", "H"),
    "keymem":  (945, 350, 100, 50, "KEY MEMORY", ["(outside)"], "mem", ""),
    "sig":     (40, 530, 500, 70, "SIGNATURE", ["the signature's bytes, each at its place"], "sig", ""),
    "engine":  (570, 530, 500, 70, "HASH ENGINE", ["SHA-256 for every box: requests in, answers out"], "engine", ""),
}


def top(name, used=None, order=None, title=None, notes=()):
    """The top picture. `used`: the routes and boxes an operation uses (the others are drawn faint), in `order`."""
    s = Svg(1110, 690 if title is None else 720)
    dy = 0 if title is None else 30
    if title:
        s.text(40, 22, title, 15, bold=True)

    def sh(pts):
        return [(x, y + dy) for x, y in pts]

    quiet = set()
    if used is not None:
        quiet = {b for b in BOXES if b not in used and b not in ("control", "keymem", "key", "engine")}
    for key, (x, y, w, h, t, lines, kind, badges) in BOXES.items():
        s.box(x, y + dy, w, h, t, lines, kind, dashed=(key == "keymem"), faint=(key in quiet), badges=badges)
    s.arrow(sh([(1000, 350), (1000, 310)]), HASH, both=True)
    for key, (pts, label, at, color, dashed, both) in ROUTES.items():
        faint = used is not None and key not in used
        num = (order.index(key) + 1) if (order and key in order) else None
        s.arrow(sh(pts), color, label, (at[0], at[1] + dy) if at else None, faint=faint, num=num, dashed=dashed, both=both,
                width=1.6 if color == PIECE else 2)
    for x, y, text in notes:
        s.text(x, y + dy, text, 11, color=NODE, bold=True)
    # the legend: the kinds of wire
    ly = 628 + dy
    s.arrow([(40, ly - 4), (76, ly - 4)], NODE)
    s.text(84, ly, "a node: 16 bytes as four words on a stream", 11)
    s.arrow([(340, ly - 4), (376, ly - 4)], PIECE, width=1.6)
    s.text(384, ly, "a piece of the signature, with its place", 11)
    s.arrow([(640, ly - 4), (676, ly - 4)], HASH)
    s.text(684, ly, "words of the key memory", 11)
    s.arrow([(40, ly + 20), (76, ly + 20)], CTRL, dashed=True)
    s.text(84, ly + 24, "numbers, not on a stream (set up once, or asked for)", 11)
    s.parts.append(f'<rect x="384" y="{ly + 12}" width="16" height="16" rx="3" fill="{HASH}"/>')
    s.text(392, ly + 24, "H", 11, "middle", PAPER, bold=True)
    s.text(406, ly + 24, "has a request stream to the HASH ENGINE and an answer stream back", 11)
    s.text(40, ly + 46, "Not drawn: CONTROL's start and idle wires to every box, and the two bytes of the key (the tree's shape and depth) that are"
           " plain wires to the boxes.", 10, color=HASH)
    return name, s.render()


# =================================================================================================
# The circuit: inside the boxes
# =================================================================================================

def engine():
    s = Svg(1110, 426)
    s.text(40, 22, "Inside the HASH ENGINE", 15, bold=True)
    names = ["message hash", "chains", "tree", "spine", "key port"]
    for i, n in enumerate(names):
        y = 50 + 62 * i
        s.box(40, y, 130, 38, n, (), "box")
        s.arrow([(170, y + 13), (250, y + 13)], HASH)
        s.arrow([(250, y + 27), (170, y + 27)], HASH)
    s.box(250, 50, 130, 298, "SHARE", ["requests: one", "whole frame at a", "time, from", "whoever has one;", "each is numbered", "", "answers: must", "come back in", "that order; each", "to the client its", "header names"], "engine")
    s.text(40, 414, "The answers pass through one register on their way from the pool to SHARE (not drawn).", 10, color=HASH)
    s.arrow([(380, 110), (440, 110)], HASH, "requests", (384, 103))
    s.box(440, 60, 170, 110, "MESSAGE FORMER", ["an address and", "some values", "(for a secret: the", "key's seed, kept here)", "-> SHA-256 blocks"], "engine")
    s.arrow([(610, 110), (660, 110)], HASH, "blocks", (614, 103))
    s.box(660, 50, 410, 246, "POOL", (), "engine")
    s.box(680, 85, 90, 190, "deal", ["a frame", "to each", "core in", "turn"], "out")
    for i in range(4):
        y = 85 + 49 * i
        s.box(800, y, 130, 40, f"core {i}", (), "box")
        s.arrow([(770, y + 20), (800, y + 20)], HASH)
        s.arrow([(930, y + 20), (960, y + 20)], HASH)
    s.box(960, 85, 90, 190, "collect", ["answers", "in the", "same", "turn"], "out")
    s.arrow([(1005, 275), (1005, 322), (380, 322)], HASH, "answers, in the order asked", (560, 316))
    s.arrow([(105, 336), (105, 396), (865, 396), (865, 276)], CTRL, "the key's start state, written into every core", (560, 390), dashed=True)
    s.arrow([(525, 396), (525, 170)], CTRL, "the key's seed", (440, 390), dashed=True)
    s.dot(525, 396, CTRL)
    return "engine", s.render()


def core():
    s = Svg(1110, 380)
    s.text(40, 22, "Inside one core of the pool", 15, bold=True)
    s.arrow([(40, 100), (130, 100)], HASH, "a request:\nheader, blocks", (40, 70))
    s.box(130, 60, 150, 80, "the block", ["as it arrives", "(room for two)"], "mem")
    s.box(130, 170, 150, 60, "headers", ["until each is answered"], "mem")
    s.arrow([(280, 100), (350, 100)], HASH, "a word\na round", (286, 80))
    s.box(350, 60, 170, 80, "the schedule", ["the 16 words behind", "the round (kept twice)"], "mem")
    s.arrow([(520, 100), (590, 100)], HASH, "W", (548, 93))
    s.box(590, 50, 220, 130, "eight working words", ["a b c d e f g h", "one round a clock,", "64 rounds a block", "", "with three words of the", "schedule: the wide registers"], "box")
    s.box(590, 215, 220, 60, "round constants", ["a table of 64, in logic"], "box")
    s.arrow([(700, 215), (700, 180)], HASH)
    s.box(880, 50, 190, 80, "the key's start state", ["written into every core", "when the engine is loaded"], "mem")
    s.box(880, 160, 190, 80, "the state", ["between a message's blocks,", "and until the answer has gone"], "mem")
    s.arrow([(880, 90), (810, 90)], HASH, "start", (826, 83))
    s.arrow([(880, 190), (810, 150)], HASH, both=True)
    s.text(818, 200, "start, and", 11, color=HASH)
    s.text(818, 213, "+ at the end", 11, color=HASH)
    s.arrow([(975, 240), (975, 320), (40, 320)], HASH, "an answer: the header, then the state (eight words, or the first four)", (330, 313))
    s.arrow([(205, 230), (205, 320)], HASH)
    s.text(40, 358, "Yellow: block RAM. Grey: flip-flops and logic. A block is 69 clocks: four to load the state, 64 rounds, one to finish"
           " (the state it began from is added to what the rounds made);", 11)
    s.text(40, 372, "the next block's words are taken off the stream meanwhile. \"Kept twice\": a second copy, so that two words can be read in one clock.", 11)
    return "core", s.render()


def chainsbox():
    s = Svg(1110, 456)
    s.text(40, 22, "Inside CHAINS, making a one-time key", 15, bold=True)
    s.arrow([(40, 110), (430, 110)], CTRL, "which key: layer, tree, number (CONTROL's)", (44, 103), dashed=True)
    s.arrow([(40, 340), (150, 340)], NODE, "16 bytes to sign", (44, 333))
    s.box(150, 150, 200, 130, "the values", ["one place a chain,", "four words: the value", "the chain has got to"], "mem")
    s.box(150, 305, 200, 70, "the digits", ["the 16 bytes as they came;", "three more: 480 - their sum"], "mem")
    s.box(430, 70, 210, 100, "a request", ["address: which key,", "which chain, which step", "value: the chain's", "(a secret: no value)"], "box")
    s.arrow([(350, 162), (430, 162)], HASH)
    s.arrow([(640, 100), (800, 100)], HASH)
    s.box(430, 184, 210, 60, "which is next", ["chain 0..34, round 0..15,", "asked without waiting"], "ctl")
    s.arrow([(535, 184), (535, 170)], CTRL, dashed=True)
    s.box(800, 70, 110, 310, "HASH", ["ENGINE"], "engine")
    s.arrow([(800, 330), (700, 330)], HASH, "an answer:", (716, 306))
    s.text(716, 348, "the chain's", 11, color=HASH)
    s.text(716, 361, "next value", 11, color=HASH)
    s.arrow([(700, 330), (700, 264), (350, 264)], HASH, "back into its place", (372, 258))
    s.box(430, 300, 210, 70, "is this the value", ["at the chain's digit?", "(round = digit)"], "ctl")
    s.arrow([(350, 345), (430, 345)], CTRL, dashed=True)
    s.arrow([(700, 330), (640, 330)], HASH)
    s.arrow([(535, 370), (535, 404), (1070, 404)], PIECE, "yes: a copy to SIGNATURE, with the chain's number", (545, 422))
    s.arrow([(250, 150), (250, 44), (1070, 44)], NODE, "the leaf: the answer to the last request of all, the hash of every chain's top", (420, 38))
    s.text(40, 400, "Round 0 asks for every chain's secret, by address", 11)
    s.text(40, 414, "alone (the engine has the seed); rounds 1 to 15 step", 11)
    s.text(40, 428, "every chain once. Then the tops: 521 or 570 compressions.", 11)
    s.text(40, 448, "A few-time tree's leaves are the same machine with two rounds: 32 chains a row, round 0 the secrets, round 1 the leaves,"
           " and every top goes out as a leaf.", 11)
    return "chainsbox", s.render()


def treebox():
    s = Svg(1110, 410)
    s.text(40, 22, "Inside TREE", 15, bold=True)
    s.arrow([(40, 290), (150, 290)], NODE, "leaves, in order", (44, 283))
    # the levels: two places each
    s.box(150, 50, 300, 290, "the nodes held", (), "mem")
    for i, name in enumerate(("the top", "level 2", "level 1", "level 0")):
        y = 84 + 62 * i
        s.text(166, y + 26, name, 11, color=HASH)
        if i == 0:
            s.rect(230, y, 204, 40, PAPER, INK)
            s.text(332, y + 24, "the root", 11, "middle", HASH)
            continue
        s.rect(230, y, 96, 40, PAPER, INK)
        s.rect(338, y, 96, 40, PAPER, INK)
        s.text(278, y + 24, "left", 11, "middle", HASH)
        s.text(386, y + 24, "right", 11, "middle", HASH)
    s.box(540, 60, 210, 90, "a level with both", ["places full is a pair:", "a join is asked for,", "and the level is empty again"], "box")
    s.arrow([(450, 105), (540, 105)], HASH, "left + right", (456, 98))
    s.arrow([(750, 90), (880, 90)], HASH)
    s.box(880, 60, 100, 140, "HASH", ["ENGINE"], "engine")
    s.arrow([(880, 190), (450, 190)], HASH, "an answer: a node of the level above, to its place there", (470, 184))
    s.box(540, 232, 210, 78, "is it beside the path?", ["its number = the path's", "number there, last bit flipped"], "ctl")
    s.arrow([(820, 190), (820, 270), (750, 270)], HASH)
    s.dot(820, 190, HASH)
    s.arrow([(1070, 232), (700, 232)], CTRL, "which leaf's path (CONTROL's)", (850, 224), dashed=True)
    s.arrow([(645, 310), (645, 344), (1070, 344)], PIECE, "yes: a copy to SIGNATURE as it arrives, with its level (a leaf likewise)",
            (655, 362))
    s.arrow([(300, 50), (300, 36), (1030, 36), (1030, 300), (1070, 300)], NODE, "the one node of the top level: the root", (800, 294))
    s.text(40, 384, "A node's number is its place in its level, counted from the left: even goes left, odd goes right. Joins of different levels"
           " are in the hash engine at once;", 11)
    s.text(40, 398, "an answer always finds its place free, because the place was reserved when the join was asked for.", 11)
    return "treebox", s.render()


def write(check=False):
    os.makedirs(OUT, exist_ok=True)
    pics = [
        chains(), tree(), spine(), tower(), layout(),
        top("top"),
        top("op-keygen", used={"load", "leaf_tree", "root_tkey", "leaf_spine", "root_skey", "chains", "tree", "spine"},
            order=["load", "leaf_tree", "root_tkey", "leaf_spine", "root_skey"], title="Making a key",
            notes=[(540, 144, "512 leaves"), (592, 318, "D + 1 leaves")]),
        top("op-prepare", used={"load", "leaf_spine", "root_skey", "chains", "spine"},
            order=["load", "leaf_spine", "root_skey"], title="Preparing the stateful tree",
            notes=[(592, 318, "D + 1 leaves")]),
        top("op-stateful", used={"words", "tosign", "leaf_spine", "root_skey", "sig_msg", "sig_chains", "sig_spine",
                                 "msg", "chains", "spine", "sig"},
            order=["words", "tosign", "leaf_spine", "root_skey"], title="A stateful signature"),
        top("op-stateless", used={"load", "words", "picks", "leaf_tree", "root_back", "root_tkey", "sig_msg", "sig_chains",
                                  "sig_tree", "msg", "chains", "tree", "sig"},
            order=["load", "words", "picks", "leaf_tree", "root_back", "root_tkey"], title="A stateless signature",
            notes=[(836, 112, "4 and 5 fifteen times: for the ten"), (836, 126, "few-time trees, then the five layers")]),
        engine(), core(), chainsbox(), treebox(),
    ]
    stale = []
    names = set()
    for name, text in pics:
        assert all(ord(c) < 128 for c in text), name
        names.add(name + ".svg")
        path = os.path.join(OUT, name + ".svg")
        if check:
            if not os.path.exists(path) or open(path).read() != text:
                stale.append(name)
        else:
            with open(path, "w") as fh:
                fh.write(text)
    stale += [n for n in os.listdir(OUT) if n not in names]
    return stale


if __name__ == "__main__":
    if write("--check" in sys.argv) and "--check" in sys.argv:
        sys.exit("docs/img is not what docs/diagrams.py draws")
