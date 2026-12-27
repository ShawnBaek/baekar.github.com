#!/usr/bin/env python3
"""Converts the weights of XFeat (xfeat.pt, Apache-2.0) to the network file of BaekAR.

    python3 -I tools/models/convert_xfeat.py xfeat.pt xfeat.baekarnet

Needs only the Python standard library. Reads the tensors without running any
code from the file. The layout of the output is described in
Sources/BaekARVision/NeuralNetwork.swift.
"""
import array, collections, io, math, pickle, struct, sys, zipfile


def read_tensors(path):
    archive = zipfile.ZipFile(path)
    root = archive.namelist()[0].split("/")[0]

    class Reader(pickle.Unpickler):
        def find_class(self, module, name):
            if (module, name) == ("collections", "OrderedDict"):
                return collections.OrderedDict
            if (module, name) == ("torch._utils", "_rebuild_tensor_v2"):
                return lambda storage, offset, size, stride, *rest: (storage, offset, size)
            if module == "torch" and name.endswith("Storage"):
                return name
            raise pickle.UnpicklingError(f"{module}.{name} is not allowed")

        def persistent_load(self, key):
            return key[1], key[2]

    out = {}
    for name, ((kind, key), offset, size) in Reader(io.BytesIO(archive.read(f"{root}/data.pkl"))).load().items():
        if kind != "FloatStorage":
            continue
        values = array.array("f", archive.read(f"{root}/data/{key}"))
        out[name] = (values[offset:offset + math.prod(size)], size)
    return out


CONV, NORMALIZE, AVERAGE_POOL, ADD, RESIZE_LIKE, SIGMOID, UNFOLD = range(7)
nodes = []


def node(kind, inputs, numbers=(), weights=()):
    """Returns the number of the node's result; 0 is the input of the network."""
    nodes.append((kind, inputs, numbers, weights))
    return len(nodes)


def main(source, target):
    t = read_tensors(source)

    def conv(x, name, stride=1, norm=None, relu=False):
        w, (o, i, h, k) = t[name + ".weight"]
        bias = list(t[name + ".bias"][0]) if name + ".bias" in t else [0.0] * o
        scale = [1.0] * o
        if norm:
            # Batch normalization is a scale and an offset once training is over.
            scale = [1 / math.sqrt(v + 1e-5) for v in t[norm + ".running_var"][0]]
            bias = [(b - m) * s for b, m, s in zip(bias, t[norm + ".running_mean"][0], scale)]
        # out, in, y, x -> out, y, x, in
        weights = [w[((a * i + d) * h + b) * k + c] * scale[a] for a in range(o) for b in range(h) for c in range(k) for d in range(i)]
        return node(CONV, [x], [o, i, h, k, stride, h // 2, h // 2, int(relu), 0], weights + bias)

    def layer(x, name, stride=1):
        return conv(x, name + ".layer.0", stride, name + ".layer.1", True)

    image = node(NORMALIZE, [0])
    x = image
    for n, stride in enumerate([1, 2, 1, 2]):
        x = layer(x, f"block1.{n}", stride)
    x = node(ADD, [x, conv(node(AVERAGE_POOL, [image], [4]), "skip1.1")])
    x = layer(layer(x, "block2.0"), "block2.1")
    x3 = layer(layer(layer(x, "block3.0", 2), "block3.1"), "block3.2")
    x4 = layer(layer(layer(x3, "block4.0", 2), "block4.1"), "block4.2")
    x5 = layer(layer(layer(layer(x4, "block5.0", 2), "block5.1"), "block5.2"), "block5.3")
    x = node(ADD, [node(ADD, [x3, node(RESIZE_LIKE, [x4, x3])]), node(RESIZE_LIKE, [x5, x3])])
    features = conv(layer(layer(x, "block_fusion.0"), "block_fusion.1"), "block_fusion.2")
    reliability = node(SIGMOID, [conv(layer(layer(features, "heatmap_head.0"), "heatmap_head.1"), "heatmap_head.2")])
    corners = node(UNFOLD, [image], [8])
    for n in range(3):
        corners = layer(corners, f"keypoint_head.{n}")
    corners = conv(corners, "keypoint_head.3")

    out = bytearray(b"BKNN")
    outputs = [features, corners, reliability]
    out += struct.pack("<4I", 1, len(nodes), len(outputs), 1)
    out += struct.pack(f"<{len(outputs)}I", *outputs)
    for kind, inputs, numbers, weights in nodes:
        out += struct.pack(f"<4I{len(inputs) + len(numbers)}I", kind, len(inputs), len(numbers), len(weights), *inputs, *numbers)
        out += struct.pack(f"<{len(weights)}e", *weights)
        out += bytes(-len(out) % 4)
    with open(target, "wb") as f:
        f.write(out)
    print(f"{target}: {len(nodes)} layers, {sum(len(n[3]) for n in nodes)} weights, {len(out)} bytes")


main(*sys.argv[1:])
