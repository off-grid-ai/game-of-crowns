#!/usr/bin/env python3
"""A piece of a glTF asset pack as its own small glTF (W15, 2026-12-05).

The game read a whole pack to use one piece of it: the market pack (84 meshes, 127 textures at 2048 px, ~700 MB of
video memory) was opened for a handcart and two melons. This writes a glTF with only the nodes whose names start with
one of the given prefixes (and their parents, so placement is kept), and only the meshes, materials, textures, images,
accessors and buffer views they use. It points at the pack's own .bin and image files (relative paths), so nothing is
copied on disk and the game loads only that piece's textures.

    python3 tools/gltf_subset.py <pack.gltf> <out.gltf> <prefix> [<prefix> ...]
"""
import json
import os
import sys


def subset(src: str, out: str, prefixes: list[str]) -> dict:
    g = json.load(open(src))
    nodes = g["nodes"]
    parent = {}
    for i, n in enumerate(nodes):
        for c in n.get("children", []):
            parent[c] = i
    want = {i for i, n in enumerate(nodes) if any(n.get("name", "").startswith(p) for p in prefixes)}
    # A wanted node's whole subtree and every parent up to the root.
    stack = list(want)
    while stack:
        for c in nodes[stack.pop()].get("children", []):
            if c not in want:
                want.add(c)
                stack.append(c)
    for i in list(want):
        while i in parent:
            i = parent[i]
            want.add(i)
    if not want:
        sys.exit("no node starts with " + ", ".join(prefixes))

    remap = {}  # kind -> {old index: new index}
    kept = {}  # kind -> [items]

    def take(kind: str, i: int) -> int:
        m = remap.setdefault(kind, {})
        if i not in m:
            m[i] = len(kept.setdefault(kind, []))
            kept[kind].append(None)
            kept[kind][m[i]] = fix(kind, json.loads(json.dumps(g[kind][i])))
        return m[i]

    def tex_refs(v):
        # Every {"index": n} under a material is a texture reference.
        if isinstance(v, dict):
            for k, x in v.items():
                if k == "index" and isinstance(x, int):
                    v[k] = take("textures", x)
                else:
                    tex_refs(x)
        elif isinstance(v, list):
            for x in v:
                tex_refs(x)

    def fix(kind: str, item: dict) -> dict:
        if kind == "meshes":
            for p in item["primitives"]:
                p["attributes"] = {k: take("accessors", a) for k, a in p["attributes"].items()}
                if "indices" in p:
                    p["indices"] = take("accessors", p["indices"])
                if "material" in p:
                    p["material"] = take("materials", p["material"])
                for t in p.get("targets", []):
                    for k in t:
                        t[k] = take("accessors", t[k])
        elif kind == "accessors":
            if "bufferView" in item:
                item["bufferView"] = take("bufferViews", item["bufferView"])
            for s in ("indices", "values"):
                if s in item.get("sparse", {}):
                    item["sparse"][s]["bufferView"] = take("bufferViews", item["sparse"][s]["bufferView"])
        elif kind == "materials":
            tex_refs(item)
        elif kind == "textures":
            if "source" in item:
                item["source"] = take("images", item["source"])
            if "sampler" in item:
                item["sampler"] = take("samplers", item["sampler"])
        elif kind == "images":
            if "bufferView" in item:
                item["bufferView"] = take("bufferViews", item["bufferView"])
            if "uri" in item and not item["uri"].startswith("data:"):
                item["uri"] = rel(item["uri"])
        elif kind == "bufferViews":
            item["buffer"] = take("buffers", item["buffer"])
        elif kind == "buffers":
            if "uri" in item and not item["uri"].startswith("data:"):
                item["uri"] = rel(item["uri"])
        elif kind == "skins":
            item["joints"] = [node_map[j] for j in item["joints"] if j in node_map]
            if "inverseBindMatrices" in item:
                item["inverseBindMatrices"] = take("accessors", item["inverseBindMatrices"])
            if item.get("skeleton") in node_map:
                item["skeleton"] = node_map[item["skeleton"]]
        return item

    src_dir = os.path.dirname(os.path.abspath(src))
    out_dir = os.path.dirname(os.path.abspath(out))

    def rel(uri: str) -> str:
        return os.path.relpath(os.path.join(src_dir, uri), out_dir).replace(os.sep, "/")

    order = sorted(want)
    node_map = {old: new for new, old in enumerate(order)}
    new_nodes = []
    for old in order:
        n = json.loads(json.dumps(nodes[old]))
        if "children" in n:
            n["children"] = [node_map[c] for c in n["children"] if c in node_map]
            if not n["children"]:
                del n["children"]
        new_nodes.append(n)
    for n in new_nodes:
        if "mesh" in n:
            n["mesh"] = take("meshes", n["mesh"])
        if "skin" in n:
            n["skin"] = take("skins", n["skin"])
        if "camera" in n:
            del n["camera"]
    scene_roots = [node_map[r] for r in g["scenes"][g.get("scene", 0)]["nodes"] if r in node_map]

    outg = {k: g[k] for k in ("asset", "extensionsUsed", "extensionsRequired") if k in g}
    outg["scene"] = 0
    outg["scenes"] = [{"nodes": scene_roots}]
    outg["nodes"] = new_nodes
    for kind in ("meshes", "materials", "textures", "images", "samplers", "accessors", "bufferViews", "buffers", "skins"):
        if kept.get(kind):
            outg[kind] = kept[kind]
    os.makedirs(out_dir, exist_ok=True)
    json.dump(outg, open(out, "w"), indent=1)
    return {k: len(v) for k, v in kept.items()} | {"nodes": len(new_nodes)}


if __name__ == "__main__":
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    print(subset(sys.argv[1], sys.argv[2], sys.argv[3:]))
