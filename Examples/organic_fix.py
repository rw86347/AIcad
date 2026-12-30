#!/usr/bin/env python3
"""Fix loop: send OpenSCAD error back to Grok once. Never prints the API key."""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import organic_grok as og

EX = og.EX
err = open(os.path.join(EX, "organic_test_openscad.log"), encoding="utf-8", errors="replace").read()
conv = json.load(open(os.path.join(EX, ".organic_conversation.json")))
scad = open(os.path.join(EX, "organic_test.scad"), encoding="utf-8").read()
F = og.FENCE
messages = conv["messages"] + [
    {"role": "assistant", "content": conv["reply"]},
    {"role": "system", "content": "Current OpenSCAD model (edit this when the user asks for a change, and return the full updated model):\n" + F + "openscad\n" + scad + "\n" + F},
    {"role": "user", "content": "OpenSCAD failed to compile the current model. Fix the code and return the full corrected model.\n\nCompiler output:\n" + err[-4000:]},
]
text, dt, usage, model = og.call(messages)
print("fix response seconds: %.1f" % dt, "usage:", json.dumps(usage))
open(os.path.join(EX, "organic_test_grok_fix_reply.md"), "w", encoding="utf-8").write(text)
code = og.extract(text)
if not code:
    print("Fix reply contained no code block")
    sys.exit(3)
open(os.path.join(EX, "organic_test.scad"), "w", encoding="utf-8").write(code + "\n")
print("updated organic_test.scad, lines:", code.count("\n") + 1)
