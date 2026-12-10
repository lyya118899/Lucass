"""Angkor Skin Studio backend: Unity3D (Android) -> iOS ASTC converter.
Run:  uvicorn main:app --host 0.0.0.0 --port $PORT
"""
import gc
import json
import logging
import os
import re
import tempfile
import zipfile
from pathlib import Path

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import StreamingResponse
from starlette.background import BackgroundTask
from starlette.concurrency import run_in_threadpool

try:
    import UnityPy
    from UnityPy.enums import TextureFormat
    UNITYPY_OK = True
except Exception as exc:  # keep / and /health alive even if import fails
    UnityPy = None
    TextureFormat = None
    UNITYPY_OK = False
    logging.exception("UnityPy import failed: %s", exc)

log = logging.getLogger("converter")
logging.basicConfig(level=logging.INFO)

app = FastAPI(title="Angkor Skin Studio Converter", version="1.0.0")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"],
                   allow_headers=["*"], expose_headers=["X-Convert-Report"])

CHUNK = 1024 * 1024
BLOCKS = {"4x4", "6x6", "8x8", "12x12"}
IOS_PLATFORM = 9
# Textures matching these keep alpha (always encoded as ASTC RGBA, never RGB)
ALPHA_KEYS = ("effect", "fx", "vfx", "particle", "trail", "slash", "hit",
              "aura", "glow", "ui", "icon")
TEXT_KEYS = ALPHA_KEYS + ("shader", "sound", "audio", "bank", "config", "ini",
                          "json", "lua", "txt")


def has_key(name: str, keys=ALPHA_KEYS) -> bool:
    n = (name or "").lower()
    return any(k in n for k in keys)


@app.get("/")
def root():
    return {"service": "Angkor Skin Studio Converter", "status": "ok",
            "unitypy": UNITYPY_OK, "convert": "POST /convert"}


@app.get("/health")
def health():
    return {"status": "ok", "unitypy": UNITYPY_OK}


# --------------------------------------------------------------------------
# Single bundle pipeline (6 stages)
# --------------------------------------------------------------------------
def process_bundle(src: Path, dst: Path, block: str, shadows: str,
                   remap: dict) -> dict:
    rep = {"file": src.name, "textures_converted": 0, "textures_skipped": 0,
           "errors": 0, "materials": 0, "shaders": 0, "variants": 0,
           "effect_assets": 0, "remapped": 0, "ok": True}
    env = None
    saved_bytes = None
    try:
        # ---- Stage 1: read bundle, set iOS platform --------------------
        env = UnityPy.load(str(src))
        try:
            from UnityPy.enums import BuildTarget
            ios = getattr(BuildTarget, "iPhone", IOS_PLATFORM)
        except Exception:
            ios = IOS_PLATFORM
        try:
            for sf in list(getattr(env, "assets", []) or []):
                try:
                    sf.target_platform = ios
                except Exception:
                    pass
        except Exception:
            pass
        objs = list(env.objects)
        for obj in objs:
            if obj.type.name == "BuildSettings":
                try:
                    tree = obj.read_typetree()
                    if "platform" in tree:
                        tree["platform"] = IOS_PLATFORM
                        obj.save_typetree(tree)
                except Exception:
                    rep["errors"] += 1

        # ---- Stage 2: inspect Android assets ---------------------------
        shader_names = {}   # (file id, path_id) -> shader name
        shader_by_name = {}  # (file id, name) -> path_id
        for obj in objs:
            try:
                t = obj.type.name
                if t == "Shader":
                    rep["shaders"] += 1
                    d = obj.read()
                    nm = getattr(d, "m_Name", "") or getattr(
                        getattr(d, "m_ParsedForm", None), "m_Name", "") or ""
                    fid = id(obj.assets_file)
                    shader_names[(fid, obj.path_id)] = nm
                    if nm:
                        shader_by_name[(fid, nm)] = obj.path_id
                elif t == "Material":
                    rep["materials"] += 1
                elif t == "ShaderVariantCollection":
                    rep["variants"] += 1
                if t in ("Texture2D", "Material", "Shader", "AudioClip",
                         "TextAsset", "ParticleSystem", "Sprite"):
                    nm = getattr(obj, "container", None) or ""
                    if has_key(str(nm), TEXT_KEYS):
                        rep["effect_assets"] += 1
            except Exception:
                rep["errors"] += 1

        # ---- Stage 3: match shaders (text rules + shader_remap) --------
        for obj in objs:
            if obj.type.name != "Material":
                continue
            try:
                tree = obj.read_typetree()
                fid = id(obj.assets_file)
                ref = tree.get("m_Shader") or {}
                cur = shader_names.get((fid, ref.get("m_PathID", 0)), "")
                changed = False
                target = remap.get(cur)
                if target and (fid, target) in shader_by_name:
                    ref["m_PathID"] = shader_by_name[(fid, target)]
                    tree["m_Shader"] = ref
                    rep["remapped"] += 1
                    changed = True
                # ---- Stage 6a: shadows strip (never on effect/glow) ----
                if shadows == "strip" and not has_key(tree.get("m_Name", "")):
                    floats = (tree.get("m_SavedProperties") or {}).get(
                        "m_Floats")
                    if isinstance(floats, list):
                        for item in floats:
                            try:
                                if isinstance(item, (list, tuple)):
                                    if "shadow" in str(item[0]).lower():
                                        item[1] = 0.0
                                        changed = True
                                elif isinstance(item, dict) and "first" in item:
                                    if "shadow" in str(item["first"]).lower():
                                        item["second"] = 0.0
                                        changed = True
                            except Exception:
                                pass
                if changed:
                    obj.save_typetree(tree)
            except Exception:
                rep["errors"] += 1  # unsupported shader/material: keep as is

        # ---- Stage 4: ShaderVariantCollection kept untouched -----------
        # Variants are never stripped; the platform flag set in Stage 1 keeps
        # ShaderVariants.unity3d / ShaderVariantsInBattle.unity3d iOS-valid.

        # ---- Stage 5 + 6: convert textures with alpha handling ---------
        for obj in objs:
            if obj.type.name != "Texture2D":
                continue
            try:
                tex = obj.read()
                name = getattr(tex, "m_Name", "") or ""
                effect = has_key(name)
                if (getattr(tex, "m_Width", 0) < 4 or
                        getattr(tex, "m_Height", 0) < 4):
                    rep["textures_skipped"] += 1
                    continue
                img = tex.image
                if img is None:
                    rep["textures_skipped"] += 1
                    continue
                alpha = False
                if "A" in img.getbands():
                    alpha = img.getchannel("A").getextrema()[0] < 255
                if img.mode != "RGBA":
                    img = img.convert("RGBA")
                kind = "RGBA" if (alpha or effect) else "RGB"
                fmt = getattr(TextureFormat, f"ASTC_{kind}_{block}")
                try:
                    tex.set_image(img, target_format=fmt)
                except TypeError:
                    tex.image = img
                tex.save()
                rep["textures_converted"] += 1
            except Exception as exc:
                rep["errors"] += 1
                log.warning("texture failed in %s: %s", src.name, exc)

        # ---- Stage 6b: save bundle -------------------------------------
        saved_bytes = env.file.save(packer="lz4")
        dst.write_bytes(saved_bytes)
    except Exception as exc:
        rep["ok"] = False
        rep["error"] = str(exc)[:200]
        log.exception("bundle failed: %s", src.name)
        dst.write_bytes(src.read_bytes())  # never lose the original
    finally:
        try:
            del env
        except Exception:
            pass
        try:
            del saved_bytes
        except Exception:
            pass
        gc.collect()
    return rep


def run_job(workdir: Path, in_path: Path, original_name: str, block: str,
            shadows: str, remap: dict) -> tuple:
    out_zip = workdir / "out.zip"
    reports = []
    work = workdir / "work"
    work.mkdir(exist_ok=True)
    counter = 0

    def convert_to_bytes_path(raw: Path) -> Path:
        nonlocal counter
        counter += 1
        dst = work / f"out_{counter}.bin"
        reports.append(process_bundle(raw, dst, block, shadows, remap))
        return dst

    with zipfile.ZipFile(out_zip, "w", zipfile.ZIP_DEFLATED,
                         compresslevel=1) as zout:
        if original_name.lower().endswith(".zip"):
            with zipfile.ZipFile(in_path) as zin:
                for info in zin.infolist():  # keeps exact order and arcname
                    if info.is_dir():
                        zout.writestr(info, b"")
                        continue
                    arc = info.filename
                    if arc.lower().endswith(".unity3d"):
                        raw = work / "in.bin"
                        with zin.open(info) as s, open(raw, "wb") as d:
                            while True:
                                b = s.read(CHUNK)
                                if not b:
                                    break
                                d.write(b)
                        dst = convert_to_bytes_path(raw)
                        zout.write(dst, arcname=arc)
                        raw.unlink(missing_ok=True)
                        dst.unlink(missing_ok=True)
                    else:  # .ini .json .lua .txt .bank .wav .ogg ... intact
                        with zin.open(info) as s, zout.open(
                                zipfile.ZipInfo(arc, info.date_time),
                                "w") as d:
                            while True:
                                b = s.read(CHUNK)
                                if not b:
                                    break
                                d.write(b)
        else:
            dst = convert_to_bytes_path(in_path)
            zout.write(dst, arcname=Path(original_name).name)
            dst.unlink(missing_ok=True)
    return out_zip, reports


def iter_file(path: Path):
    with open(path, "rb") as f:
        while True:
            b = f.read(CHUNK)
            if not b:
                break
            yield b


@app.post("/convert")
async def convert(file: UploadFile = File(...),
                  target_platform: str = Form("ios"),
                  shadows: str = Form("keep"),
                  astc_block_size: str = Form("6x6"),
                  shader_remap: str = Form("")):
    if not UNITYPY_OK:
        raise HTTPException(500, "UnityPy is not available on the server")
    name = os.path.basename(file.filename or "upload.unity3d")
    low = name.lower()
    if not (low.endswith(".unity3d") or low.endswith(".zip")):
        raise HTTPException(400, "Only .unity3d and .zip are supported")
    if astc_block_size not in BLOCKS:
        raise HTTPException(400, f"astc_block_size must be one of {sorted(BLOCKS)}")
    if shadows not in ("keep", "strip"):
        raise HTTPException(400, "shadows must be 'keep' or 'strip'")
    if target_platform.lower() != "ios":
        raise HTTPException(400, "Only target_platform=ios is supported")
    remap = {}
    if shader_remap.strip():
        try:
            remap = json.loads(shader_remap)
            if not isinstance(remap, dict):
                raise ValueError
        except Exception:
            raise HTTPException(400, "shader_remap must be a JSON object")

    td = tempfile.TemporaryDirectory()
    try:
        workdir = Path(td.name)
        in_path = workdir / ("input.zip" if low.endswith(".zip") else "input.bin")
        with open(in_path, "wb") as f:
            while True:
                chunk = await file.read(CHUNK)  # 1 MB streaming
                if not chunk:
                    break
                f.write(chunk)
        await file.close()
        out_zip, reports = await run_in_threadpool(
            run_job, workdir, in_path, name, astc_block_size, shadows, remap)
    except HTTPException:
        td.cleanup()
        raise
    except Exception as exc:
        td.cleanup()
        log.exception("convert failed")
        raise HTTPException(500, f"Conversion failed: {exc}")

    stem = Path(name).stem
    summary = {
        "bundles": len(reports),
        "textures": sum(r["textures_converted"] for r in reports),
        "errors": sum(r["errors"] for r in reports),
        "failed": [r["file"] for r in reports if not r["ok"]][:10],
    }
    headers = {
        "Content-Disposition": f'attachment; filename="{stem}_converted.zip"',
        "X-Convert-Report": json.dumps(summary, ensure_ascii=True),
        "Content-Length": str(out_zip.stat().st_size),
    }
    return StreamingResponse(iter_file(out_zip), media_type="application/zip",
                             headers=headers,
                             background=BackgroundTask(td.cleanup))
