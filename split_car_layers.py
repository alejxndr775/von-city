"""Split assets/vehicles/car.svg into the two runtime layers the game loads.

Traffic cars are recolored by tinting only the painted body. The original
artwork is a single SVG, so this tool extracts it into two canvases with the
exact same size/viewBox (the quads must line up pixel-for-pixel):

  car_body.svg    painted shell + mirrors: the only layer that gets tinted
  car_lights.svg  glass, head/tail lamps, bumper trim, glare, badge: keeps
                  its authored colors, so paint never darkens the windows
                  and lenses into a nearly black car

Run from the repo root:  python split_car_layers.py
The elements are selected by their path `d` prefix, which is stable for the
current artwork. Re-check the rendered split if car.svg is ever redrawn.
"""

import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
SRC = HERE / "assets" / "vehicles" / "car.svg"
OUT_BODY = HERE / "assets" / "vehicles" / "car_body.svg"
OUT_LIGHTS = HERE / "assets" / "vehicles" / "car_lights.svg"

# Painted body: the two mirror ears and the main shell. Everything else is
# glass/lamps/trim and stays untinted.
BODY_D_PREFIXES = (
    "M363.06545,248.52622",  # mirror ear, one side
    "M360.06546,113.54697",  # mirror ear, other side
    "M189.97099,228.92028",  # main painted shell
)


def wrap(header: str, elements: list[str], note: str) -> str:
    return (
        header
        + f"<!-- {note} -->\n"
        + '<g transform="translate(-171.30208,-112.34543)">\n'
        + '<g stroke-miterlimit="10">\n'
        + "\n".join(elements)
        + "\n</g>\n</g>\n</svg>\n"
    )


def main() -> None:
    svg = SRC.read_text(encoding="utf-8")
    # Header keeps the original canvas (width/height/viewBox) and defs. Defs
    # are copied whole to both layers: unused gradients are harmless and it
    # keeps the two canvases exactly aligned.
    header = svg[: svg.index('<g transform="translate')]
    inner_start = svg.index('stroke-miterlimit="10">') + len(
        'stroke-miterlimit="10">')
    inner = svg[inner_start: svg.rindex("</g>")]
    elements = re.findall(r"<(?:path|text)\b.*?(?:/>|</text>)", inner, re.DOTALL)

    def is_body(el: str) -> bool:
        if not el.startswith("<path"):
            return False
        d = el[el.index('d="') + 3:]
        return d.startswith(BODY_D_PREFIXES)

    body = [el for el in elements if is_body(el)]
    lights = [el for el in elements if not is_body(el)]
    if len(body) != len(BODY_D_PREFIXES):
        raise SystemExit(
            f"expected {len(BODY_D_PREFIXES)} body paths, found {len(body)}; "
            "car.svg artwork changed, update BODY_D_PREFIXES")

    OUT_BODY.write_text(wrap(
        header, body,
        "Generated from car.svg by split_car_layers.py: painted body. "
        "Runtime tints this layer only."), encoding="utf-8")
    OUT_LIGHTS.write_text(wrap(
        header, lights,
        "Generated from car.svg by split_car_layers.py: glass, lamps and "
        "trim. Never tinted. Must keep the same canvas as car_body.svg."),
        encoding="utf-8")
    print(f"wrote {OUT_BODY.name} ({len(body)} elems) and "
          f"{OUT_LIGHTS.name} ({len(lights)} elems)")


if __name__ == "__main__":
    main()
