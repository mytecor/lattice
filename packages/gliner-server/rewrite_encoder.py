"""Specialize the pinned GLiNER self-attention export to equal Q/K lengths."""

import argparse
from hashlib import file_digest
import json
from pathlib import Path

import onnx
from onnx import helper


ENCODER_HASH = "345c9f767ab4ea91ac675ce7d1ad53a12941b3609539853883556e9b754a9b7a"
RELATIVE_POSITIONS = "/encoder/encoder/layer.0/attention/self/Cast_1_output_0"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    with args.source.open("rb") as source:
        if file_digest(source, "sha256").hexdigest() != ENCODER_HASH:
            raise ValueError("unexpected ONNX source hash")

    model = onnx.load(args.source, load_external_data=False)
    producers = {output: node for node in model.graph.node for output in node.output}
    rewritten = []
    for node in model.graph.node:
        if node.op_type != "If":
            continue
        cast = producers[node.input[0]]
        negate = producers[cast.input[0]]
        equal = producers[negate.input[0]]
        if [cast.op_type, negate.op_type, equal.op_type] != ["Cast", "Not", "Equal"]:
            raise ValueError(f"unexpected condition in {node.name}")
        if len(equal.input) != 2 or any(producers[name].op_type != "Squeeze" for name in equal.input):
            raise ValueError(f"unexpected sequence length comparison in {node.name}")
        branches = {attribute.name: attribute.g for attribute in node.attribute}
        branch = branches["else_branch"]
        if len(branch.node) != 1 or len(branch.output) != 1 or len(node.output) != 1:
            raise ValueError(f"unexpected branch arity in {node.name}")
        identity = branch.node[0]
        if identity.op_type != "Identity" or list(identity.input) != [RELATIVE_POSITIONS]:
            raise ValueError(f"unexpected relative-position value in {node.name}")
        if list(identity.output) != [branch.output[0].name]:
            raise ValueError(f"unexpected branch result in {node.name}")
        old_name = node.name
        node.CopyFrom(helper.make_node("Identity", [RELATIVE_POSITIONS], list(node.output), name=old_name))
        rewritten.append(old_name)
    if len(rewritten) != 12:
        raise ValueError(f"expected 12 self-attention conditions, got {len(rewritten)}")
    onnx.save(model, args.destination)
    onnx.checker.check_model(args.destination)
    print(json.dumps({"replaced_if": rewritten, "output": args.destination.name}), flush=True)


if __name__ == "__main__":
    main()
