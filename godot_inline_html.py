#!/usr/bin/env python3
"""Export a Godot 4 Web preset and pack the result into one self-contained HTML file.

Example:
    python godot_inline_html.py --project ./my_game --preset Web --output ./dist/my_game.html

The resulting HTML embeds the exported engine JavaScript, WASM, PCK, audio worklets,
and other files produced by the web export. It can be distributed as one file.
"""
from __future__ import annotations

import argparse
import base64
import html
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import unquote, urlsplit


SCRIPT_TAG_RE = re.compile(r"<script\b(?P<attrs>[^>]*)>\s*</script\s*>", re.IGNORECASE | re.DOTALL)
SRC_RE = re.compile(r"\bsrc\s*=\s*([\"'])(.*?)\1", re.IGNORECASE | re.DOTALL)
HREF_RE = re.compile(r"\bhref\s*=\s*([\"'])(.*?)\1", re.IGNORECASE | re.DOTALL)
THREADS_RE = re.compile(r"\bGODOT_THREADS_ENABLED\s*=\s*(true|false)\s*;", re.IGNORECASE)
CONFIG_RE = re.compile(r"\b(?:const|let|var)\s+GODOT_CONFIG\s*=\s*.*?;", re.DOTALL)
ATTR_RE = re.compile(r"\b(src|href)\s*=\s*([\"'])(.*?)\2", re.IGNORECASE | re.DOTALL)

# Files with these extensions may be embedded into src/href attributes as data URLs.
IMAGE_MIME = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".gif": "image/gif",
    ".webp": "image/webp",
    ".svg": "image/svg+xml",
    ".ico": "image/x-icon",
}


def local_basename(url: str) -> str:
    """Return the final path component, ignoring query strings and URL escaping."""
    value = html.unescape(url.strip())
    if not value or value.startswith(("data:", "blob:", "#", "javascript:")):
        return ""
    parts = urlsplit(value)
    if parts.scheme in ("http", "https"):
        return ""
    return unquote(Path(parts.path).name)


def mime_for(name: str) -> str:
    suffix = Path(name).suffix.lower()
    if suffix == ".wasm":
        return "application/wasm"
    if suffix == ".pck":
        return "application/octet-stream"
    if suffix in (".js", ".mjs"):
        return "text/javascript"
    if suffix == ".json":
        return "application/json"
    if suffix in IMAGE_MIME:
        return IMAGE_MIME[suffix]
    if suffix in (".woff", ".woff2", ".ttf", ".otf"):
        return "font/" + suffix[1:]
    return "application/octet-stream"


def make_runtime_bootstrap(resources: dict[str, str]) -> str:
    """Return the JS shim that serves embedded exports to Godot's usual loader."""
    payload = json.dumps(resources, separators=(",", ":"), ensure_ascii=True)
    # The payload contains base64 strings only, so it is safe to place in a JS object.
    return r"""/* Godot single-file resource loader */
(() => {
  'use strict';
  const __godotInlineFiles = PAYLOAD_PLACEHOLDER;
  const __godotDecoded = new Map();

  function __godotName(value) {
    let raw;
    if (typeof Request !== 'undefined' && value instanceof Request) raw = value.url;
    else if (typeof URL !== 'undefined' && value instanceof URL) raw = value.href;
    else raw = String(value);
    try {
      const parsed = new URL(raw, document.baseURI);
      if ((parsed.protocol === 'http:' || parsed.protocol === 'https:') &&
          parsed.origin !== window.location.origin) return '';
      return decodeURIComponent(parsed.pathname.split('/').pop() || '');
    } catch (_) {
      return decodeURIComponent(raw.split(/[?#]/)[0].split('/').pop() || '');
    }
  }

  function __godotBytes(name) {
    if (!Object.prototype.hasOwnProperty.call(__godotInlineFiles, name)) return null;
    if (__godotDecoded.has(name)) return __godotDecoded.get(name);
    const binary = atob(__godotInlineFiles[name]);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    __godotDecoded.set(name, bytes);
    return bytes;
  }

  const __godotOriginalFetch = window.fetch.bind(window);
  window.fetch = function(input, init) {
    const method = (init && init.method) || (input instanceof Request && input.method) || 'GET';
    const name = method.toUpperCase() === 'GET' ? __godotName(input) : '';
    const bytes = name ? __godotBytes(name) : null;
    if (bytes) {
      return Promise.resolve(new Response(bytes.slice(), {
        status: 200,
        headers: { 'Content-Type': __godotMime(name), 'Content-Length': String(bytes.byteLength) }
      }));
    }
    return __godotOriginalFetch(input, init);
  };

  function __godotMime(name) {
    if (name.endsWith('.wasm')) return 'application/wasm';
    if (name.endsWith('.pck')) return 'application/octet-stream';
    if (name.endsWith('.js') || name.endsWith('.mjs')) return 'text/javascript';
    if (name.endsWith('.json')) return 'application/json';
    if (name.endsWith('.png')) return 'image/png';
    return 'application/octet-stream';
  }

  // AudioWorklet.addModule() fetches its URL outside window.fetch. Serve Godot's
  // exported worklet modules through blob URLs made from the embedded source.
  function __godotPatchAudioWorklet(worklet) {
    if (!worklet) return worklet;
    const proto = Object.getPrototypeOf(worklet);
    if (!proto || proto.__godotInlineWorkletPatched || typeof proto.addModule !== 'function') return worklet;
    const originalAddModule = proto.addModule;
    Object.defineProperty(proto, '__godotInlineWorkletPatched', { value: true });
    proto.addModule = function(moduleUrl, options) {
      const name = __godotName(moduleUrl);
      const bytes = name && (name.endsWith('.audio.worklet.js') || name.endsWith('.audio.position.worklet.js'))
        ? __godotBytes(name) : null;
      if (bytes) {
        const source = new TextDecoder().decode(bytes);
        const blobUrl = URL.createObjectURL(new Blob([source], { type: 'text/javascript' }));
        return originalAddModule.call(this, blobUrl, options);
      }
      return originalAddModule.call(this, moduleUrl, options);
    };
    return worklet;
  }

  try {
    const baseProto = window.BaseAudioContext && BaseAudioContext.prototype;
    const descriptor = baseProto && Object.getOwnPropertyDescriptor(baseProto, 'audioWorklet');
    if (descriptor && descriptor.get && descriptor.configurable) {
      Object.defineProperty(baseProto, 'audioWorklet', {
        configurable: descriptor.configurable,
        enumerable: descriptor.enumerable,
        get() { return __godotPatchAudioWorklet(descriptor.get.call(this)); }
      });
    } else if (typeof AudioWorklet !== 'undefined' && AudioWorklet.prototype) {
      __godotPatchAudioWorklet(AudioWorklet.prototype);
    }
  } catch (err) {
    console.warn('Could not patch Godot audio worklet loading:', err);
  }
})();
""".replace("PAYLOAD_PLACEHOLDER", payload)


def find_main_script(html_text: str, html_path: Path) -> tuple[str, Path]:
    """Find the local JS source referenced by the exported HTML."""
    expected = html_path.with_suffix(".js")
    if expected.is_file():
        return expected.name, expected

    for match in SCRIPT_TAG_RE.finditer(html_text):
        src = SRC_RE.search(match.group("attrs"))
        if not src:
            continue
        name = local_basename(src.group(2))
        candidate = html_path.parent / name
        if name.endswith(".js") and candidate.is_file():
            return name, candidate
    raise RuntimeError(f"Couldn't find the Godot engine JavaScript file (expected {expected.name}).")


def inline_html_references(html_text: str, stage: Path, resource_names: set[str]) -> tuple[str, set[str]]:
    """Inline local images/icons and remove PWA manifest links."""
    removed: set[str] = set()
    # The service worker and manifest cannot help in a single-file HTML document.
    html_text = re.sub(
        r"<link\b(?=[^>]*\brel\s*=\s*([\"'])manifest\1)[^>]*>\s*",
        "",
        html_text,
        flags=re.IGNORECASE | re.DOTALL,
    )

    def replace_attr(match: re.Match[str]) -> str:
        attr, quote, raw_url = match.group(1), match.group(2), match.group(3)
        name = local_basename(raw_url)
        if not name or name not in resource_names:
            return match.group(0)
        file_path = stage / name
        mime = IMAGE_MIME.get(file_path.suffix.lower())
        if not mime or not file_path.is_file():
            return match.group(0)
        encoded = base64.b64encode(file_path.read_bytes()).decode("ascii")
        removed.add(name)
        return f"{attr}={quote}data:{mime};base64,{encoded}{quote}"

    html_text = ATTR_RE.sub(replace_attr, html_text)
    return html_text, removed


def bundle_export(stage: Path, output_path: Path, base_name: str = "game") -> tuple[int, int]:
    """Bundle the files produced by a Godot Web export into a self-contained HTML."""
    html_path = stage / f"{base_name}.html"
    if not html_path.is_file():
        raise RuntimeError(f"Godot export didn't create {html_path.name}.")
    html_text = html_path.read_text(encoding="utf-8")
    js_name, js_path = find_main_script(html_text, html_path)

    for required in (f"{base_name}.wasm", f"{base_name}.pck"):
        if not (stage / required).is_file():
            raise RuntimeError(f"Godot export is missing {required}.")

    thread_match = THREADS_RE.search(html_text)
    if thread_match and thread_match.group(1).lower() == "true":
        raise RuntimeError(
            "This export has GODOT_THREADS_ENABLED=true. Disable 'Use Threads' in the Web export preset, "
            "then run the script again. Threaded Godot web exports require cross-origin isolation headers, "
            "which a standalone HTML file cannot provide."
        )

    # We intentionally don't rely on a PWA service worker: a single HTML file has no
    # separate service-worker script and cannot install one from a file:// URL.
    html_text = re.sub(
        r"((?:const|let|var)\s+GODOT_CONFIG\s*=\s*.*?;)",
        r"\1\nGODOT_CONFIG.serviceWorker = ''; // disabled for single-file export",
        html_text,
        count=1,
        flags=re.DOTALL,
    )

    # Inline the primary Engine class JavaScript into its existing script tag.
    engine_js = js_path.read_text(encoding="utf-8")
    engine_js = re.sub(r"(?m)^\s*//# sourceMappingURL=.*$", "", engine_js)
    # Prevent a literal closing-script sequence inside JS strings/comments from closing
    # the HTML element while the browser parses this file.
    engine_js = re.sub(r"</script", r"<\\/script", engine_js, flags=re.IGNORECASE)
    replaced_main_script = False

    def replace_main_tag(match: re.Match[str]) -> str:
        nonlocal replaced_main_script
        src = SRC_RE.search(match.group("attrs"))
        if not src or local_basename(src.group(2)) != js_name:
            return match.group(0)
        replaced_main_script = True
        return "<script>\n" + engine_js + "\n</script>"

    html_text = SCRIPT_TAG_RE.sub(replace_main_tag, html_text)
    if not replaced_main_script:
        raise RuntimeError(f"Couldn't replace the HTML script reference to {js_name}.")

    # Prepare every runtime file except the engine JS, HTML shell, PWA files, and images
    # which were referenced by the shell and have their own data: URLs.
    skip_names = {html_path.name, js_path.name}
    for path in stage.iterdir():
        low = path.name.lower()
        if low.endswith(".service.worker.js") or low.endswith(".offline.html") or low.endswith(".manifest.json"):
            skip_names.add(path.name)
        if low.endswith(".map"):
            skip_names.add(path.name)
        # This helper targets standard Godot exports. Web Workers cannot be made reliable
        # for file:// delivery via the fetch shim; Godot's threaded export is rejected above.
        if low.endswith(".worker.js") and not low.endswith(".service.worker.js"):
            raise RuntimeError(
                f"Found {path.name}, a separate Web Worker script. This single-file builder doesn't support custom workers."
            )

    # Inline images referenced by src/href and leave those bytes out of the runtime map.
    available_names = {p.name for p in stage.iterdir() if p.is_file() and p.name not in skip_names}
    html_text, inlined_images = inline_html_references(html_text, stage, available_names)
    skip_names.update(inlined_images)

    resources: dict[str, str] = {}
    for path in sorted(stage.iterdir()):
        if not path.is_file() or path.name in skip_names:
            continue
        # The primary JS file was inlined above. All other exported files become
        # embedded resources served by the shim, including PCK/WASM/audio worklets.
        resources[path.name] = base64.b64encode(path.read_bytes()).decode("ascii")

    bootstrap = make_runtime_bootstrap(resources)
    config_match = CONFIG_RE.search(html_text)
    if not config_match:
        raise RuntimeError("Couldn't find GODOT_CONFIG in the generated HTML shell.")
    html_text = html_text[:config_match.start()] + bootstrap + "\n" + html_text[config_match.start():]

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(html_text, encoding="utf-8")
    return output_path.stat().st_size, len(resources)


def locate_godot(explicit: str | None) -> str:
    if explicit:
        # Permit either a PATH command (e.g. godot) or a concrete executable path.
        found = shutil.which(explicit)
        if found:
            return found
        candidate = Path(explicit).expanduser()
        if candidate.is_file():
            return str(candidate.resolve())
        raise RuntimeError(f"Godot executable not found: {explicit}")
    for candidate in ("godot", "godot4", "Godot_v4.4-stable_win64_console.exe"):
        found = shutil.which(candidate)
        if found:
            return found
    raise RuntimeError(
        "Couldn't find Godot in PATH. Pass --godot /path/to/godot (or add it to PATH)."
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Export a Godot 4 Web preset and package it as one self-contained HTML file."
    )
    parser.add_argument("--project", default=".", help="Godot project folder (default: current folder).")
    parser.add_argument("--preset", default="Web", help="Export preset name from export_presets.cfg (default: Web).")
    parser.add_argument("--output", default="build/game.html", help="Output HTML file (default: build/game.html).")
    parser.add_argument("--godot", default=None, help="Godot executable path/name. By default, search PATH.")
    parser.add_argument("--debug", action="store_true", help="Use Godot's debug export instead of release export.")
    parser.add_argument(
        "--bundle-dir",
        default=None,
        help="Skip exporting and bundle an existing Web export folder instead (expects game.html/game.js/game.wasm/game.pck).",
    )
    args = parser.parse_args()

    output_path = Path(args.output).expanduser().resolve()
    try:
        if args.bundle_dir:
            stage = Path(args.bundle_dir).expanduser().resolve()
            size, resource_count = bundle_export(stage, output_path)
        else:
            project = Path(args.project).expanduser().resolve()
            if not (project / "project.godot").is_file():
                raise RuntimeError(f"No project.godot found in project folder: {project}")
            godot = locate_godot(args.godot)
            output_path.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(prefix="godot-inline-") as temp_dir:
                stage = Path(temp_dir)
                exported_html = stage / "game.html"
                export_mode = "--export-debug" if args.debug else "--export-release"
                command = [
                    godot,
                    "--headless",
                    "--path",
                    str(project),
                    export_mode,
                    args.preset,
                    str(exported_html),
                ]
                print("Running:", subprocess.list2cmdline(command) if os.name == "nt" else " ".join(command))
                completed = subprocess.run(command, cwd=str(project), check=False)
                if completed.returncode != 0:
                    raise RuntimeError(f"Godot export failed with exit code {completed.returncode}.")
                size, resource_count = bundle_export(stage, output_path)

        mib = size / (1024 * 1024)
        print(f"Created: {output_path}")
        print(f"Size: {mib:.2f} MiB; embedded runtime files: {resource_count}")
        print("This is a single HTML file; no adjacent .wasm/.pck/.js files are needed.")
        return 0
    except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
