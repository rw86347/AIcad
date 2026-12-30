#!/usr/bin/env python3
"""End-to-end AIcad organic-shape test. Never prints the API key."""
import json, os, re, sys, time, urllib.request, urllib.error

ROOT = "/Users/rwilson/Dropbox/dev/AIcad"
EX = os.path.join(ROOT, "Examples")
os.makedirs(EX, exist_ok=True)
ENDPOINT = "https://api.x.ai/v1/chat/completions"
MODEL = "grok-4.7"
BT = chr(96)
FENCE = BT * 3

def load_key():
    p = os.path.expanduser("~/.ssh/openai.key")
    if os.path.isfile(p):
        k = open(p, encoding="utf-8").read().strip()
        if k:
            return k, "~/.ssh/openai.key"
    env = os.environ.get("XAI_API_KEY", "").strip()
    if env:
        return env, "XAI_API_KEY"
    p2 = os.path.expanduser("~/.ssh/openAI.keys")
    if os.path.isfile(p2):
        lines = [l.strip() for l in open(p2, encoding="utf-8", errors="replace")]
        for i, l in enumerate(lines):
            if "grok" in l.lower():
                if ":" in l:
                    rest = l.split(":", 1)[1].strip()
                    if rest:
                        return rest, "~/.ssh/openAI.keys"
                j = i + 1
                while j < len(lines) and not lines[j]:
                    j += 1
                if j < len(lines):
                    return lines[j], "~/.ssh/openAI.keys (grok key)"
    return None, None

KEY, KEY_SOURCE = load_key()

def redact(s):
    if KEY:
        s = s.replace(KEY, "[REDACTED]")
    return s

src = open(os.path.join(ROOT, "Sources/AIcad/GrokService.swift"), encoding="utf-8").read()
m = re.search(r'static let systemPrompt = """\n(.*?)\n\s*"""', src, re.S)
SYSTEM = m.group(1) if m else "You are an expert OpenSCAD designer."
SYSTEM = "\n".join(line[4:] if line.startswith("    ") else line for line in SYSTEM.split("\n"))

PROMPT = """Design an organic, biomorphic desktop vase / wave-form planter as a genuinely organic 3D-printable OpenSCAD model. Requirements:

- Overall height about 140 mm. Footprint roughly 90 mm across at the widest point, with a tapered, slightly narrower base around 60 mm that sits flat on the build plate (Z = 0).
- The body should be a smooth lofted organic form: build it from many stacked cross-sections (at least 40 slices) whose radius varies smoothly with height, for example a gentle S-curve or vase profile that swells in the lower third, narrows at a waist, and flares again toward the rim. Each cross-section should itself be organic, not a plain circle: use a superellipse or a circle modulated by several sine lobes so the outline is softly lobed and asymmetric, and twist the lobes gradually with height (about 60 to 120 degrees total twist) so the surface flows.
- Blend consecutive slices with hull() between thin extruded slices so the skin is smooth and continuous, with no visible steps.
- Add flowing vertical ribs: 7 to 9 rounded ribs that follow the body and spiral gently with the twist, raised about 2 to 3 mm, with rounded profiles, fading out near the base and the rim.
- Make it a real vase/planter: hollow it with a wall thickness of about 3 mm, leaving a closed bottom about 4 mm thick, and an open, softly rounded rim. The inside should follow the outer organic shape.
- Use smooth curves: $fn = 96 or higher for the final render is fine, but keep it reasonable.
- Use parameters at the top (height, base radius, wall thickness, rib count, twist, lobe count) and modules for the profile functions.
- The result must be a single manifold solid that OpenSCAD can export to STL without warnings about non-manifold geometry.

Return the complete OpenSCAD code in one openscad code block."""

def call(messages):
    body = json.dumps({"model": MODEL, "messages": messages, "stream": False}).encode()
    req = urllib.request.Request(ENDPOINT, data=body, method="POST")
    req.add_header("Content-Type", "application/json")
    req.add_header("Authorization", "Bearer " + KEY)
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=600) as r:
            data = json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        txt = redact(e.read().decode(errors="replace"))[:800]
        raise SystemExit("HTTP %s from Grok: %s" % (e.code, txt))
    dt = time.time() - t0
    msg = data["choices"][0]["message"]
    content = msg.get("content")
    if isinstance(content, list):
        content = "".join(p.get("text", "") for p in content)
    usage = data.get("usage", {})
    return content or "", dt, usage, data.get("model")

def extract(text):
    pattern = FENCE + r"([A-Za-z0-9_-]*)[^\S\n]*\n(.*?)(?:" + FENCE + r"|\Z)"
    blocks = re.findall(pattern, text, re.S)
    for lang, body in blocks:
        if lang.lower() in ("openscad", "scad"):
            return body.strip()
    for lang, body in blocks:
        if lang == "":
            return body.strip()
    return None

def main():
    if not KEY:
        print("NO KEY AVAILABLE")
        return 2
    print("key source:", KEY_SOURCE)
    print("system prompt loaded from GrokService.swift:", "yes" if m else "no (fallback)")
    messages = [
        {"role": "system", "content": SYSTEM},
        {"role": "system", "content": "There is no current OpenSCAD model yet. Create a new one from the user's request."},
        {"role": "user", "content": PROMPT},
    ]
    text, dt, usage, model = call(messages)
    print("model:", model, "response seconds: %.1f" % dt, "usage:", json.dumps(usage))
    open(os.path.join(EX, "organic_test_grok_reply.md"), "w", encoding="utf-8").write(text)
    code = extract(text)
    if not code:
        print("No OpenSCAD code block found. Reply saved.")
        return 3
    out = os.path.join(EX, "organic_test.scad")
    open(out, "w", encoding="utf-8").write(code + "\n")
    print("saved", out, "lines:", code.count("\n") + 1, "chars:", len(code))
    prose = re.sub(FENCE + r".*?" + FENCE, "", text, flags=re.S).strip()
    print("Grok description:", prose[:600])
    json.dump({"messages": messages, "reply": text}, open(os.path.join(EX, ".organic_conversation.json"), "w"), indent=1)
    return 0

if __name__ == "__main__":
    sys.exit(main())
