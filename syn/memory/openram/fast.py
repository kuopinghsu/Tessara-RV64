"""Faster versions of some OpenRAM functions; run.sh hooks them into its copy of the compiler.

The router of OpenRAM compares every shape with every other shape in Python loops: hours for a macro
with a few hundred data bits.  Here the same comparisons are done on numpy arrays.  The results do not
change: with the same PYTHONHASHSEED (the router iterates over sets) the layout is the same, polygon
by polygon, as the one of the original functions (check.sh compares them on small macros).
"""
import heapq
from copy import deepcopy
import numpy as np

# ---- layout reader (gdsMill) --------------------------------------------------------------------
def patch_layout(mod):
    cls, same = mod.VlsiLayout, mod.sameLPP

    def entries(self, name, lpp):
        """coordinates of the shapes of one structure on a layer: (is rectangle, flat list of coordinates)"""
        s = self.structures[str(name)].boundaries
        memo = self.__dict__.setdefault("_fast", {}); k = (str(name), str(lpp), len(s))
        if k not in memo:
            r = []
            for b in s:
                if same((b.drawingLayer, b.purposeLayer), lpp):
                    if len(b.coordinates) != 5: r.append((False, [(p[0], p[1]) for p in b.coordinates]))
                    else: r.append((True, [(b.coordinates[0][0], b.coordinates[0][1]), (b.coordinates[2][0], b.coordinates[2][1])]))
            memo[k] = r
        return memo[k]

    def getShapesInStructure(self, lpp, structure):
        name, o, u, v = structure
        e = entries(self, name, lpp); out = []
        if not e: return out
        a, b, c, d = float(u[0][0]), float(v[0][0]), float(u[1][0]), float(v[1][0]); ox, oy = o[0].item(), o[1].item()
        for rect, pts in e:
            q = [(x * a + y * b, x * c + y * d) for x, y in pts]
            if rect:
                (x0, y0), (x1, y1) = q
                out.append((min(x0, x1) + ox, min(y0, y1) + oy, max(x0, x1) + ox, max(y0, y1) + oy))
            else: out.append(tuple(z for x, y in q for z in (x + ox, y + oy)))
        return out
    cls.getShapesInStructure = getShapesInStructure

    def measureSizeInStructure(self, structure, cell):
        name, o, u, v = structure
        s = self.structures[str(name)].boundaries
        if not s: return cell
        memo = self.__dict__.setdefault("_fast", {}); k = (str(name), len(s))
        if k not in memo: memo[k] = np.array([[b.coordinates[0][0], b.coordinates[0][1], b.coordinates[2][0], b.coordinates[2][1]] for b in s], float).T
        x0, y0, x1, y1 = memo[k]; a, b, c, d = float(u[0][0]), float(v[0][0]), float(u[1][0]), float(v[1][0]); ox, oy = float(o[0][0]), float(o[1][0])
        p, q, r, t = x0 * a + y0 * b, x0 * c + y0 * d, x1 * a + y1 * b, x1 * c + y1 * d
        n = [np.minimum(p, r) + ox, np.minimum(q, t) + oy, np.maximum(p, r) + ox, np.maximum(q, t) + oy]
        if cell[0] and cell[1] and cell[2] and cell[3] and all(z.all() for z in n):
            return [min(cell[0], float(n[0].min())), min(cell[1], float(n[1].min())), max(cell[2], float(n[2].max())), max(cell[3], float(n[3].max()))]
        for z in zip(*n): cell = self.updateBoundary([float(w) for w in z], cell)         # a border at 0 starts again, as in the original
        return cell
    cls.measureSizeInStructure = measureSizeInStructure

    process = cls.processLabelPins
    def processLabelPins(self, lpp):
        labels = self.getTexts(lpp)
        if not labels: return                                                               # the shapes are not needed
        import openram.tech
        if hasattr(openram.tech, "layer_override"): return process(self, lpp)
        shapes = self.getAllShapes(lpp); c = np.array([s[:4] for s in shapes], float).reshape(-1, 4).T
        for t in labels:
            x, y = [w * self.units[0] for w in t.coordinates[0]]; name = t.textString[:-1] if t.textString[-1] == "\x00" else t.textString
            self.pins.setdefault(name, []).append([(lpp, shapes[i]) for i in np.nonzero((x >= c[0]) & (x <= c[2]) & (y >= c[1]) & (y <= c[3]))[0]])
    cls.processLabelPins = processLabelPins

# ---- netlist ------------------------------------------------------------------------------------
class plist(list):
    """pins of a net, with a set to find them"""
def patch_net(cls, debug):
    def connect_pin(self, pin):
        if type(self.pins) is not plist: self.pins = plist(self.pins); self.pins.ids = set()
        p = self.pins
        if len(p.ids) != len(p): p.ids = {id(x) for x in p}
        if id(pin) in p.ids: debug.warning("pin {} was already connected to net {}".format(pin.name, self.name))
        else: p.append(pin); p.ids.add(id(pin))
    cls.connect_pin = connect_pin

# ---- router: lists of shapes --------------------------------------------------------------------
class shapes:
    """arrays of the rectangles and cores (before inflation) of a list of shapes"""
    def __init__(self, router, objs=()):
        self.router = router; self.n = 0; self.obj = []; self.a = np.empty((64, 10)); self.alive = np.empty(64, bool)
        for o in objs: self.add(o)
    def add(self, s):
        if self.n == len(self.a): self.a = np.concatenate([self.a, np.empty_like(self.a)]); self.alive = np.concatenate([self.alive, np.empty_like(self.alive)])
        (l, u), (cl, cu) = s.rect, s.get_core().rect
        self.a[self.n] = (l.x, l.y, u.x, u.y, cl.x, cl.y, cu.x, cu.y, self.router.get_zindex(s.lpp), self.router.get_zindex(s.get_core().lpp))
        self.alive[self.n] = True; self.obj.append(s); self.n += 1
    def cols(self): return self.a[:self.n].T
    def sync(self, objs):
        """the list may have grown since the last use"""
        if self.n > len(objs) or (self.n and objs[self.n - 1] is not self.obj[-1]): self.__init__(self.router, objs)
        else:
            for o in objs[self.n:]: self.add(o)
        return self
    def core_contains(self, s):
        """is the core of s inside the core of any shape"""
        c = self.cols(); (l, u) = s.get_core().rect; z = self.router.get_zindex(s.get_core().lpp)
        return bool((self.alive[:self.n] & (c[9] == z) & (l.x >= c[4]) & (u.x <= c[6]) & (l.y >= c[5]) & (u.y <= c[7])).any())
    def merge_into(self, m, order=None):
        """merge_shapes(): shapes in the core of m disappear, aligned shapes extend m; order: function giving the position of each row"""
        gone = []; cur = -1; core = m.get_core(); z = self.router.get_zindex(core.lpp); pos = None
        while True:
            c = self.cols(); l, u = core.rect
            on = self.alive[:self.n] & (c[9] == z)
            inside = on & (c[4] >= l.x) & (c[6] <= u.x) & (c[5] >= l.y) & (c[7] <= u.y)
            touch = on & (c[4] <= u.x) & (c[6] >= l.x) & (c[5] <= u.y) & (c[7] >= l.y)
            hit = np.nonzero(inside | touch & ((c[4] == l.x) & (c[6] == u.x) | (c[5] == l.y) & (c[7] == u.y)))[0]
            if not len(hit): return gone
            if pos is None: pos = order() if order else None
            p = hit if pos is None else pos[hit]; ok = p > cur
            if not ok.any(): return gone
            k = int(np.argmin(np.where(ok, p, np.iinfo(np.int64).max))); i = int(hit[k]); cur = int(p[k])
            if inside[i]:                                                                   # all shapes inside, up to the next aligned one
                al = p[ok & ~inside[hit]]; lim = al.min() if len(al) else np.iinfo(np.int64).max
                for j, q in zip(hit, p):
                    if cur <= q < lim: self.alive[j] = False; gone.append(int(j))
                cur = int(p[ok & (p < lim)].max())
            else: m.bbox([self.obj[i]]); core.bbox([self.obj[i].get_core()]); self.alive[i] = False; gone.append(i)

def patch_router(cls, graph_shape, vector):
    def find_pins(self, pin_name):
        ps = set(); ix = shapes(self)
        def order():
            at = {id(o): k for k, o in enumerate(ps)}
            return np.array([at.get(id(o), -1) for o in ix.obj], np.int64)
        for layer, b in self.layout.getAllPinShapes(str(pin_name)):
            s = graph_shape(pin_name, [vector(b[0], b[1]), vector(b[2], b[3])], layer)
            if ix.core_contains(s): continue
            for i in ix.merge_into(s, order): ps.remove(ix.obj[i])
            ps.add(s); ix.add(s)
        self.pins[pin_name] = ps; self.all_pins.update(ps)
    cls.find_pins = find_pins

    def index(self, name, objs):
        d = self.__dict__.setdefault("_ix", {})
        if name not in d or name == "pins" and d[name].n != len(objs): d[name] = shapes(self)  # a set may change its order when it grows
        return d[name].sync(objs)
    cls.index = index

    def find_blockages(self, name="blockage", shape_list=None):
        pins, ix = self.index("pins", list(self.all_pins)), self.index("blockages", self.blockages); gone = False
        for lpp in [self.vert_lpp, self.horiz_lpp]:
            for b in (self.layout.getAllShapes(lpp) if shape_list is None else shape_list):
                if shape_list is not None:
                    if b.lpp != lpp: continue
                    rect = [b.ll(), b.ur()]
                else: rect = [vector(b[0], b[1]), vector(b[2], b[3])]
                s = self.inflate_shape(graph_shape(name, rect, lpp))
                if pins.core_contains(s) or ix.core_contains(s): continue
                if ix.merge_into(s): gone = True
                ix.add(s)
        self.blockages[:] = [o for o, a in zip(ix.obj, ix.alive) if a]
        if gone:
            k = np.nonzero(ix.alive[:ix.n])[0]
            ix.a = np.concatenate([ix.a[k], np.empty((64, 10))]); ix.alive = np.concatenate([ix.alive[k], np.empty(64, bool)]); ix.obj = list(self.blockages); ix.n = len(k)
    cls.find_blockages = find_blockages

    def find_vias(self, shape_list=None):
        from openram.tech import layer
        ix = self.index("vias", self.vias)
        for b in (self.layout.getAllShapes(layer[self.via_layer_name]) if shape_list is None else shape_list):
            rect = [b.ll(), b.ur()] if shape_list is not None else [vector(b[0], b[1]), vector(b[2], b[3])]
            s = graph_shape("via", rect, self.horiz_lpp); l, u = s.rect; c = ix.cols()
            if ((l.x >= c[0]) & (u.x <= c[2]) & (l.y >= c[1]) & (u.y <= c[3])).any(): continue
            s = self.inflate_shape(s); self.vias.append(s); ix.add(s)
    cls.find_vias = find_vias

    def first(ix, core, extra):
        c = ix.cols(); l, u = core.rect
        h = extra & (c[4] <= u.x) & (c[6] >= l.x) & (c[5] <= u.y) & (c[7] >= l.y)
        return ix.obj[int(np.argmax(h))] if h.any() else None
    def convert_vias(self):
        pins = self.index("pins", list(self.all_pins)); every = np.ones(pins.n, bool)
        for v in self.vias:
            p = first(pins, v.get_core(), every)
            if p: v.rename(p.name)
    cls.convert_vias = convert_vias
    def convert_blockages(self):
        pins, vias = self.index("pins", list(self.all_pins)), self.index("vias", self.vias); z = pins.cols()[9]
        named = np.array([v.name != "via" for v in self.vias], bool)
        for b in self.blockages:
            c = b.get_core(); p = first(pins, c, z == self.get_zindex(c.lpp)) or (first(vias, c, named) if len(named) else None)
            if p: b.rename(p.name)
    cls.convert_blockages = convert_blockages

# ---- router: spanning tree of the supply pins ----------------------------------------------------
def patch_supply(cls):
    def get_mst_pairs(self, pins):
        n = len(pins); r = np.array([(p.rect[0].x, p.rect[0].y, p.rect[1].x, p.rect[1].y) for p in pins]); fake = np.array([p in self.fake_pins for p in pins])
        def dist(i):
            """distance() of pin i to all others, infinite where the original has no edge"""
            lx, ly, ux, uy = r[i]; L, B, R, T = r.T
            left, right, bottom, top = R < lx, ux < L, T < ly, uy < B
            dx = np.where(left, R - lx, np.where(right, L - ux, 0.0)); dy = np.where(bottom, T - ly, np.where(top, B - uy, 0.0))
            d = np.where((dx != 0) & (dy != 0), np.sqrt(dx * dx + dy * dy), np.abs(dx + dy))
            d[i] = 0.0
            if fake[i]: d[fake] = 0.0
            return np.where(d == 0, np.inf, d)
        done = np.zeros(n, bool); done[0] = True; best = dist(0); src = np.zeros(n, int); pairs = []
        for _ in range(n - 1):
            c = np.where(done, np.inf, best); m = c.min()
            if m == np.inf: pairs.append((pins[0], pins[0])); continue
            k = np.nonzero(c == m)[0]; t = int(k[np.argmin(src[k])])                       # the original takes the first edge in the order of source, target
            pairs.append((pins[int(src[t])], pins[t])); done[t] = True
            d = dist(t); b = (d < best) | (d == best) & (t < src); best = np.where(b, d, best); src = np.where(b, t, src)
        return pairs
    cls.get_mst_pairs = get_mst_pairs

# ---- router: search on the grid -----------------------------------------------------------------
def patch_graph(cls, graph_node, drc, snap):
    INF = float("inf")
    def create_graph(self, source, target):
        self.source, self.target = source, target; R = self.router
        margin = R.track_width + R.track_space
        region = deepcopy(source); region.bbox([target]); region = region.inflated_pin(spacing=margin)
        ix, vx = R.index("blockages", R.blockages), R.index("vias", R.vias)
        def within(i, c):
            l, u = region.rect; return (c[0] <= u.x) & (c[2] >= l.x) & (c[1] <= u.y) & (c[3] >= l.y)
        def ends(rows, extra):
            """source and target are obstacles too, unless a blockage has the same core"""
            c = ix.a[rows].T
            for s in (source, target):
                l, u = s.rect; z = R.get_zindex(s.lpp)
                if not ((c[4] == l.x) & (c[5] == l.y) & (c[6] == u.x) & (c[7] == u.y) & (c[9] == z)).any() and not any(e == s for e in extra): extra.append(s)
            return extra
        rows = np.nonzero(within(ix, ix.cols()))[0]; extra = ends(rows, [])
        vias = [vx.obj[i] for i in np.nonzero(within(vx, vx.cols()))[0]] if vx.n else []
        some = [ix.obj[i] for i in rows] + extra
        # lines of the grid
        g = drc["grid"]; xs, ys = set(), set()
        for s in some:
            m = s.__dict__.get("_edge")
            if m is None:
                l, u = s.rect; m = s._edge = (snap(l.x - g), snap(u.x + g), snap(l.y - g), snap(u.y + g))
            xs.update(m[:2]); ys.update(m[2:])
            if s.name == source.name: a, b = self.get_safe_pin_values(s); xs.update(a); ys.update(b)
        cv = [v.center() for v in vias]
        for p in cv: xs.add(p.x); ys.add(p.y)
        self.xs, self.ys = sorted(xs), sorted(ys); X, Y = self.X, self.Y = np.array(self.xs), np.array(self.ys); nx, ny = len(X), len(Y)
        # shapes at the edge of the region
        region.bbox(some); more = np.nonzero(within(ix, ix.cols()))[0]
        rows = np.union1d(rows, more); extra = ends(rows, extra); every = [ix.obj[i] for i in rows] + extra
        B = np.array([(o.rect[0].x, o.rect[0].y, o.rect[1].x, o.rect[1].y) for o in extra]).reshape(-1, 4); B = np.concatenate([ix.a[rows, :4], B])
        zz = np.concatenate([ix.a[rows, 8], [R.get_zindex(o.lpp) for o in extra]]).astype(int)
        x0, x1, y0, y1 = X.searchsorted(B[:, 0]), X.searchsorted(B[:, 2], "right"), Y.searchsorted(B[:, 1]), Y.searchsorted(B[:, 3], "right")
        # points and steps between neighbouring lines that other nets block
        bad, free = np.zeros((2, nx, ny), bool), np.zeros((2, nx, ny), bool); stepx, stepy = np.zeros((2, nx + 1, ny), bool), np.zeros((2, nx, ny + 1), bool); own = []
        for k, (i, j, m, n, z) in enumerate(zip(x0.tolist(), x1.tolist(), y0.tolist(), y1.tolist(), zz.tolist())):
            if every[k].name != source.name:
                bad[z, i:j, m:n] = True; stepx[z, i:j + 1, m:n] = True; stepy[z, i:j, m:n + 1] = True
            else: own.append((every[k], i, j, m, n, z))
        # shapes of this net: only some points are allowed (is_node_blocked)
        wide, half, space = R.track_wire, R.half_wire, snap(R.track_space + R.half_wire + g)
        near = lambda p, q: np.round(np.min([np.abs(p - w) for w in q], axis=0), 4)
        for s, i, j, m, n, z in own:
            if i == j or m == n: continue
            c = s.get_core(); (l, u), mid = c.rect, c.center(); ok = []
            for p, a, b, size, cen in ((X[i:j], l.x, u.x, c.width(), mid.x), (Y[m:n], l.y, u.y, c.height(), mid.y)):
                t = (p >= a) & (p <= b); ok.append(t & (near(p, (a, b)) >= half if size >= wide else p == cen))
            sx, sy = self.get_safe_pin_values(c); dx, dy = near(X[i:j], sx), near(Y[m:n], sy)
            good = ok[0][:, None] & ok[1][None, :]; exact = (dx == 0)[:, None] & (dy == 0)[None, :]
            bad[z, i:j, m:n] |= ~good | ~exact & (dx < space)[:, None] & (dy < space)[None, :]
            if c == source or c == target: free[z, i:j, m:n] |= good & exact
        on = self.on = ~bad | free
        # each point is linked to the next free one below and to the left if nothing is in between (search, is_probe_blocked)
        def links(on, step, own, axis):
            """on, step: [across, along]; returns the previous and next free point along the line, and whether the link to the previous one exists"""
            w, n = on.shape; at = np.where(on, np.arange(n), -1); prev = np.full((w, n + 1), -1); prev[:, 1:] = np.maximum.accumulate(at, 1)
            at = np.where(on, np.arange(n), n); nxt = np.full((w, n + 1), n); nxt[:, :n] = np.minimum.accumulate(at[:, ::-1], 1)[:, ::-1]
            cnt = np.zeros((w, n + 1), np.int32); np.cumsum(step[:, :n], 1, out=cnt[:, 1:], dtype=np.int32); row = np.arange(w)[:, None]
            P = prev[:, :n]; link = on & (P >= 0); link &= cnt[:, 1:] == cnt[row, np.maximum(P, 0) + 1]
            W, V = (X, Y) if axis else (Y, X)
            for s, i, j, m, n_, _ in own:
                if not axis: i, j, m, n_ = m, n_, i, j
                l, u = s.get_core().rect; (cl, cu), (al, au) = ((l.x, u.x), (l.y, u.y)) if axis else ((l.y, u.y), (l.x, u.x)); up = (s.rect[1].y if axis else s.rect[1].x)
                if i == j: continue
                out = (W[i:j] < cl) | (W[i:j] > cu)
                if m < n_:
                    q = P[i:j, m:n_]; link[i:j, m:n_] &= ~(out[:, None] | (V[np.maximum(q, 0)] > au) | (V[m:n_] < al)[None, :])
                t = nxt[i:j, n_]; k = np.arange(i, j); h = t < n                              # the first free point behind the shape
                if h.any():
                    t, k, o = t[h], k[h], out[h]; q = P[k, t]
                    link[k, t] &= ~((q >= 0) & (V[np.maximum(q, 0)] <= up) & (o | (V[np.maximum(q, 0)] > au) | (V[t] < al)))
            return P, nxt[:, 1:], link
        self.vert = [links(on[z], stepy[z], [o for o in own if o[5] == z], True) for z in (0, 1)]
        self.horz = [links(on[z].T, stepx[z].T, [o for o in own if o[5] == z], False) for z in (0, 1)]
        # layer changes: not next to the centre of another via
        up = on[0] & on[1]
        if vias:
            cnt = np.zeros((nx, ny), np.int32)
            for v, p in zip(vias, cv):
                l, u = v.rect; i, j, m, n = X.searchsorted(l.x), X.searchsorted(u.x, "right"), Y.searchsorted(l.y), Y.searchsorted(u.y, "right")
                cnt[i:j, m:n] += 1
                if l.x <= p.x <= u.x and l.y <= p.y <= u.y: cnt[X.searchsorted(p.x), Y.searchsorted(p.y)] -= 1
            up &= cnt == 0
        self.up = up; self.nodes = []
        def inside(s):
            z = R.get_zindex(s.lpp); l, u = s.rect; m = np.zeros_like(on)
            i, j, a, b = X.searchsorted(l.x), X.searchsorted(u.x, "right"), Y.searchsorted(l.y), Y.searchsorted(u.y, "right")
            m[z, i:j, a:b] = on[z, i:j, a:b]; return m
        s, t = inside(source), inside(target); t &= ~s
        ids = lambda m: sorted(((int(x) * ny + int(y)) * 2 + int(z)) for z, x, y in zip(*np.nonzero(m)))
        self.source_nodes, self.target_nodes = ids(s), ids(t)
    cls.create_graph = create_graph

    def find_shortest_path(self):
        xs, ys, up = self.xs, self.ys, self.up; ny = len(ys); grid = drc["grid"]
        goal = set(self.target_nodes); place = lambda n: (n // 2 // ny, n // 2 % ny, n & 1)
        tx, ty, tz = [np.array(q, float) for q in (zip(*[(xs[i], ys[j], k) for i, j, k in map(place, self.target_nodes)]) if goal else ((), (), ()))]
        def h(i, j, z): return float((np.abs(tx - xs[i]) + np.abs(ty - ys[j]) + np.abs(tz - z)).min()) if goal else INF
        def near(i, j, z):
            p, n, k = self.vert[z]
            if k[i, j]: yield i, int(p[i, j]), z
            q = int(n[i, j])
            if q < ny and k[i, q]: yield i, q, z
            p, n, k = self.horz[z]
            if k[j, i]: yield int(p[j, i]), j, z
            q = int(n[j, i])
            if q < len(xs) and k[j, q]: yield q, j, z
            if up[i, j]: yield i, j, 1 - z
        queue, closed, came, score = [], set(), {}, {}
        for n in self.source_nodes: score[n] = 0; heapq.heappush(queue, (h(*place(n)), n))
        while queue:
            cur = heapq.heappop(queue)[1]
            if cur in closed: continue
            closed.add(cur)
            if cur in goal:
                path = [cur]
                while path[-1] in came: path.append(came[path[-1]])
                return [graph_node([xs[i], ys[j], z]) for i, j, z in map(place, reversed(path))]
            i, j, z = place(cur); prev = place(came[cur]) if cur in came else None
            for a, b, c in near(i, j, z):
                d = abs(xs[i] - xs[a]) + abs(ys[j] - ys[b])
                if (i == a) != bool(z): d *= 4
                if prev and (i == prev[0], j == prev[1]) != (i == a, j == b): d += grid
                s = d + abs(z - c) * 2 + score[cur]; n = (a * ny + b) * 2 + c
                if n not in score or s < score[n]: came[n] = cur; score[n] = s; heapq.heappush(queue, (s + h(a, b, c), n))
        return None
    cls.find_shortest_path = find_shortest_path
