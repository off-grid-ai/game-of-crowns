#!/usr/bin/env python3
"""The woods' pines, one file a tree, from LOLIPOP's "Pine trees pack (lowpoly, game ready, LODs)" (CC-BY 4.0,
assets/realistic/pines/license.txt): forest.gd's kit takes one model file a tree and lets Godot's import make its
detail levels, and the pack is one scene of fifteen trees, each with three LODs and a billboard.

Each tree written here is the pack's finest level (LOD0) alone, standing Y-up on its own origin, beside the pack's
scene.bin and textures (no copy of the data). Its materials are named the way forest.gd reads a tree: the needles
"Leaf_Pine_Needles" (forest.gd is_leaf: the season tints them as pine; cut out (MASK), not blended, the threshold from woods.kit.leaf_scissor), the
trunk "Bark_Pine" (forest.gd _bark: muted by woods.kit.bark, drawn without an alpha test).

Each stands at `height` model units (data below): the height of the Quaternius pine it replaced in the woods, so a
kept realm's woods (their transforms carry each kind's scale to its true height) read the same size before a rebake.
The data's woods.kit.pine.height (metres) sets how tall a grown pine stands in the realm either way.

Run from realm/: python3 tools/split_pines.py, then import (godot --headless --import) and bake the impostors
(tools/impostor_bake.gd).
"""
import json
import os
import sys

PACK = "assets/realistic/pines/scene.gltf"
# tree in the pack -> the model units it stands (Pine_1, Pine_3 and Pine_4's merged heights, the kit pines replaced)
TREES = {"Pine_big_1": 7.3169, "Pine_big_2": 7.3922, "Pine_big_3": 10.2365}
NAMES = {"Clusters_Mat": "Leaf_Pine_Needles", "Bark_Mat": "Bark_Pine"}


def tree(g, name, height):
    nodes = g["nodes"]
    lod0 = next(i for i, n in enumerate(nodes) if n.get("name") == name + "_LOD0")
    parts = nodes[lod0]["children"]
    meshes, mats, texs, imgs, samplers, accs, views = {}, {}, {}, {}, {}, {}, {}

    def remap(table, i):
        if i not in table:
            table[i] = len(table)
        return table[i]

    out_meshes = []
    lo, hi = float("inf"), float("-inf")
    for c in parts:
        m = g["meshes"][nodes[c]["mesh"]]
        prims = []
        for p in m["primitives"]:
            q = dict(p)
            q["attributes"] = {k: remap(accs, v) for k, v in p["attributes"].items()}
            if "indices" in p:
                q["indices"] = remap(accs, p["indices"])
            if "material" in p:
                q["material"] = remap(mats, p["material"])
            a = g["accessors"][p["attributes"]["POSITION"]]
            lo, hi = min(lo, a["min"][2]), max(hi, a["max"][2])  # the pack's trees stand Z-up
            prims.append(q)
        out_meshes.append({"name": nodes[c]["name"], "primitives": prims})
        meshes[c] = len(out_meshes) - 1
    s = height / (hi - lo)
    out_accs = []
    for i in sorted(accs, key=accs.get):
        a = dict(g["accessors"][i])
        a["bufferView"] = remap(views, a["bufferView"])
        out_accs.append(a)
    out_views = [g["bufferViews"][i] for i in sorted(views, key=views.get)]
    out_mats = []
    for i in sorted(mats, key=mats.get):
        m = json.loads(json.dumps(g["materials"][i]))
        m["name"] = NAMES.get(m["name"], m["name"])
        if m.get("alphaMode") == "BLEND":
            m["alphaMode"] = "MASK"  # cut-out needles, as the kit's leaves (the pack blends them: sorted, shaded twice)
            m["alphaCutoff"] = 0.5

        def tex(ref):
            ref["index"] = remap(texs, ref["index"])

        for k in ["normalTexture", "occlusionTexture", "emissiveTexture"]:
            if k in m:
                tex(m[k])
        pbr = m.get("pbrMetallicRoughness", {})
        for k in ["baseColorTexture", "metallicRoughnessTexture"]:
            if k in pbr:
                tex(pbr[k])
        out_mats.append(m)
    out_texs = []
    for i in sorted(texs, key=texs.get):
        t = dict(g["textures"][i])
        t["source"] = remap(imgs, t["source"])
        if "sampler" in t:
            t["sampler"] = remap(samplers, t["sampler"])
        out_texs.append(t)
    # Z-up to Y-up (the pack's own root turn), scaled to its height; the pack's ground stays the origin (roots below it).
    matrix = [s, 0, 0, 0, 0, 0, -s, 0, 0, s, 0, 0, 0, 0, 0, 1]
    return {
        "asset": {"version": "2.0", "generator": "realm/tools/split_pines.py",
                  "copyright": "LOLIPOP, Pine trees pack (lowpoly, game ready, LODs), CC-BY 4.0"},
        "extensionsUsed": [e for e in g.get("extensionsUsed", []) if e == "KHR_materials_specular"],
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"name": name, "matrix": matrix, "children": list(range(1, len(out_meshes) + 1))}]
        + [{"name": out_meshes[i]["name"], "mesh": i} for i in range(len(out_meshes))],
        "meshes": out_meshes,
        "materials": out_mats,
        "textures": out_texs,
        "images": [g["images"][i] for i in sorted(imgs, key=imgs.get)],
        "samplers": [g["samplers"][i] for i in sorted(samplers, key=samplers.get)],
        "accessors": out_accs,
        "bufferViews": out_views,
        "buffers": g["buffers"],
    }


def main():
    g = json.load(open(PACK))
    base = os.path.dirname(PACK)
    for name, h in TREES.items():
        out = os.path.join(base, name.lower() + ".gltf")
        with open(out, "w") as f:
            json.dump(tree(g, name, h), f)
        print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
