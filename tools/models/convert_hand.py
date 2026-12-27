#!/usr/bin/env python3
"""Converts MediaPipe's hand landmarker (hand_landmarker.task, Apache-2.0) to the file of BaekAR's HandTracker.

    python3 -I tools/models/convert_hand.py hand_landmarker.task hand.baekarnet

Needs only the Python standard library. The output holds two networks, the one
that finds palms and the one that finds the 21 joints. Its layout is described in
Sources/BaekARVision/NeuralNetwork.swift.
"""
import struct, sys, zipfile

CONV, AVERAGE_POOL, ADD, SIGMOID, LEAK, MAXIMUM_POOL, WIDEN, ENLARGE = 0, 2, 3, 5, 7, 8, 9, 10


class Table:
    """A table of a FlatBuffers file; fields are named by their number."""

    def __init__(self, data, at):
        self.data, self.at = data, at
        self.fields = at - struct.unpack_from("<i", data, at)[0]
        self.count = (struct.unpack_from("<H", data, self.fields)[0] - 4) // 2

    def place(self, field):
        offset = struct.unpack_from("<H", self.data, self.fields + 4 + 2 * field)[0] if field < self.count else 0
        return self.at + offset if offset else 0

    def number(self, field, kind="i", default=0):
        p = self.place(field)
        return struct.unpack_from("<" + kind, self.data, p)[0] if p else default

    def follow(self, field):
        p = self.place(field)
        return p + struct.unpack_from("<I", self.data, p)[0] if p else 0

    def table(self, field):
        p = self.follow(field)
        return Table(self.data, p) if p else None

    def list(self, field, kind="i"):
        p = self.follow(field)
        return list(struct.unpack_from(f"<{struct.unpack_from('<I', self.data, p)[0]}{kind}", self.data, p + 4)) if p else []

    def tables(self, field):
        p = self.follow(field)
        at = [p + 4 + 4 * i for i in range(struct.unpack_from("<I", self.data, p)[0])] if p else []
        return [Table(self.data, a + struct.unpack_from("<I", self.data, a)[0]) for a in at]


def convert(data):
    model = Table(data, struct.unpack_from("<I", data, 0)[0])
    codes = [max(c.number(0, "b"), c.number(3)) for c in model.tables(1)]
    graph, buffers = model.tables(2)[0], model.tables(4)
    tensors = graph.tables(0)
    result = {graph.list(1)[0]: 0}
    constants, nodes = {}, []

    def shape(t):
        return tensors[t].list(0)

    def values(t):
        if t in constants:
            return values(constants[t])
        return buffers[tensors[t].number(2, "I")].list(0, "B"), tensors[t].number(1, "b")

    def floats(t):
        raw, kind = values(t)
        return struct.unpack({0: f"<{len(raw) // 4}f", 1: f"<{len(raw) // 2}e"}[kind], bytes(raw))

    def node(kind, inputs, numbers=(), weights=()):
        nodes.append((kind, inputs, list(numbers), list(weights)))
        return len(nodes)

    for op in graph.tables(3):
        code, inputs, target, options = codes[op.number(0, "I")], op.list(1), op.list(2)[0], op.table(4)
        if code == 6:  # weights stored with 16 bits
            constants[target] = inputs[0]
        elif code in (3, 4):  # convolution over all channels, of each channel
            separate = code == 4
            weights, bias = floats(inputs[1]), floats(inputs[2])
            _, height, width, _ = shape(inputs[1])
            o, i = shape(target)[3], shape(inputs[0])[3]
            stride, limits = options.number(2, "i", 1), options.number(4 if separate else 3, "b")
            size = shape(inputs[0])[1]
            # As TensorFlow does it: an odd number of zeros gives one more below and right.
            zeros = max(0, (shape(target)[1] - 1) * stride + height - size)
            if separate:  # y, x, channel -> channel, y, x
                weights = [weights[k * o + c] for c in range(o) for k in range(height * width)]
            result[target] = node(CONV, [result[inputs[0]]], [o, i, height, width, stride, zeros // 2, zeros - zeros // 2, {0: 0, 1: 1, 3: 2}[limits], int(separate)],
                                  list(weights) + list(bias))
        elif code == 9:  # every input to every output: a 1 x 1 convolution
            o, i = shape(inputs[1])
            result[target] = node(CONV, [result[inputs[0]]], [o, i, 1, 1, 1, 0, 0, 0, 0], floats(inputs[1]) + floats(inputs[2]))
        elif code == 0:
            result[target] = node(ADD, [result[i] for i in inputs])
        elif code == 14:
            result[target] = node(SIGMOID, [result[inputs[0]]])
        elif code == 17:
            result[target] = node(MAXIMUM_POOL, [result[inputs[0]]], [2])
        elif code == 23:
            result[target] = node(ENLARGE, [result[inputs[0]]], [shape(target)[1] // shape(inputs[0])[1]])
        elif code == 34:
            result[target] = node(WIDEN, [result[inputs[0]]], [shape(target)[3]])
        elif code == 40:
            result[target] = node(AVERAGE_POOL, [result[inputs[0]]], [0])
        elif code == 54:
            result[target] = node(LEAK, [result[inputs[0]]], [], floats(inputs[1]))
        elif code == 22:  # another shape: the numbers stay
            result[target] = result[inputs[0]]
        elif code != 2:  # joined outputs are returned one by one
            raise SystemExit(f"operation {code} is not supported")
    returned = []
    for t in graph.list(2):
        joined = [op.list(1) for op in graph.tables(3) if op.list(2)[0] == t and codes[op.number(0, "I")] == 2]
        returned += [result[i] for i in (joined[0] if joined else [t])]
    out = bytearray(b"BKNN") + struct.pack(f"<4I{len(returned)}I", 1, len(nodes), len(returned), shape(graph.list(1)[0])[3], *returned)
    for kind, inputs, numbers, weights in nodes:
        out += struct.pack(f"<4I{len(inputs) + len(numbers)}I", kind, len(inputs), len(numbers), len(weights), *inputs, *numbers)
        out += struct.pack(f"<{len(weights)}e", *weights)
        out += bytes(-len(out) % 4)
    return out


def main(source, target):
    archive = zipfile.ZipFile(source)
    out = b"".join(convert(archive.read(f"{name}.tflite")) for name in ("hand_detector", "hand_landmarks_detector"))
    with open(target, "wb") as f:
        f.write(out)
    print(f"{target}: {len(out)} bytes")


main(*sys.argv[1:])
