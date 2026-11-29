#!/usr/bin/env python3
"""Generate and compare cloned-voice samples across Say It models using a shared reference clip."""
import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

SKILL_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = Path(__file__).resolve().parents[4]
DEFAULT_REFERENCE = SKILL_DIR / "resources" / "zonos3-mini.wav"
DEFAULT_TRANSCRIPT_FILE = SKILL_DIR / "resources" / "zonos3-mini.txt"
DEFAULT_TEXT = (
    "Welcome back to Say It. This cloned voice sample verifies speaker "
    "conditioning across multiple sentences on Apple silicon."
)


def load_catalog() -> dict[str, dict]:
    catalog_path = REPO_ROOT / "Sources" / "SayItCore" / "Resources" / "ModelCatalog.json"
    data = json.loads(catalog_path.read_text())
    return {entry["id"]: entry for entry in data["models"]}


def default_models_root() -> Path:
    candidates = [
        REPO_ROOT / "Build" / "ModelAudit" / "models",
        Path.home() / "Library" / "Application Support" / "Say It Service (Debug)" / "Models",
        Path.home() / "Library" / "Group Containers" / "group.sh.sayit.mac" / "Models",
    ]
    for path in candidates:
        if path.is_dir():
            return path
    return candidates[0]


def discover_installed_cloning_models(catalog: dict[str, dict], models_root: Path) -> list[str]:
    installed = []
    for model_id, entry in catalog.items():
        if not entry.get("capabilities", {}).get("voiceCloning"):
            continue
        revision = entry.get("revision", "")
        if revision and (models_root / model_id / revision).is_dir():
            installed.append(model_id)
    return installed


def find_template_xctestrun(products_dir: Path) -> Path:
    candidates = sorted(
        p for p in products_dir.glob("*.xctestrun")
        if not p.name.startswith(("clone-compare-", "audit-", "gap-"))
    )
    if not candidates:
        raise FileNotFoundError(
            f"No template .xctestrun found in {products_dir}. Re-run with --build."
        )
    return candidates[-1]


def build_test_bundle(derived_data: Path, source_packages: Path) -> None:
    cmd = [
        "xcodebuild",
        "-project", str(REPO_ROOT / "SayIt.xcodeproj"),
        "-scheme", "SayIt",
        "-configuration", "Release",
        "-destination", "platform=macOS,arch=arm64",
        "-clonedSourcePackagesDirPath", str(source_packages),
        "-derivedDataPath", str(derived_data),
        "ENABLE_TESTABILITY=YES",
        "build-for-testing",
    ]
    print("Building Release test bundle...", flush=True)
    subprocess.run(cmd, cwd=REPO_ROOT, check=True)


def make_xctestrun(template: Path, model_id: str, values: dict[str, str]) -> Path:
    config = plistlib.loads(template.read_bytes())

    def visit(node):
        if isinstance(node, dict):
            if "EnvironmentVariables" in node and "TestBundlePath" in node:
                env = node["EnvironmentVariables"]
                for key in list(env):
                    if key.startswith("SAYIT_MODEL_AUDIT_"):
                        del env[key]
                env.update(values)
                env.update(HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
            for child in node.values():
                visit(child)
        elif isinstance(node, list):
            for child in node:
                visit(child)

    visit(config)
    runfile = template.parent / f"clone-compare-{model_id}.xctestrun"
    runfile.write_bytes(plistlib.dumps(config))
    return runfile


def run_model(
    template: Path,
    model_id: str,
    entry: dict,
    models_root: Path,
    reference: Path,
    transcript: str,
    text: str,
    language: str,
    output_dir: Path,
    preload: bool,
) -> dict:
    raw_wav = output_dir / f"{model_id}-clone.raw.wav"
    pcm_wav = output_dir / f"{model_id}-clone.wav"
    for path in (raw_wav, pcm_wav):
        if path.exists():
            path.unlink()

    caps = entry.get("capabilities", {})
    reqs = caps.get("voiceCloneRequirements") or {}
    values = {
        "SAYIT_MODEL_AUDIT_ID": model_id,
        "SAYIT_MODEL_AUDIT_ROOT": str(models_root),
        "SAYIT_MODEL_AUDIT_TEXT": text,
        "SAYIT_MODEL_AUDIT_OUTPUT": str(raw_wav),
        "SAYIT_MODEL_AUDIT_REFERENCE": str(reference),
        "SAYIT_MODEL_AUDIT_REPEATS": "1",
    }
    if reqs.get("transcriptRequired", True) and transcript:
        values["SAYIT_MODEL_AUDIT_REFERENCE_TEXT"] = transcript
    if caps.get("languageSelection", False) and language:
        values["SAYIT_MODEL_AUDIT_LANGUAGE"] = language
    if preload:
        values["SAYIT_MODEL_AUDIT_PRELOAD"] = "1"

    runfile = make_xctestrun(template, model_id, values)
    cmd = [
        "xcodebuild",
        "test-without-building",
        "-xctestrun", str(runfile),
        "-destination", "platform=macOS,arch=arm64",
        "-only-testing:SayItBackendTests/InstalledModelSmokeTests",
        "-parallel-testing-enabled", "NO",
    ]
    print(f"\n=== Cloning with {model_id} ===", flush=True)
    proc = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True)
    combined = proc.stdout + "\n" + proc.stderr

    record: dict[str, object] = {
        "model": model_id,
        "passed": proc.returncode == 0 and raw_wav.exists(),
        "exitCode": proc.returncode,
    }
    for line in combined.splitlines():
        if "MODEL_AUDIT_PRELOAD" in line:
            print(" ", line.strip(), flush=True)
            match = re.search(r"seconds=([^\s]+)", line)
            if match:
                record["preloadSeconds"] = float(match.group(1))
        elif "MODEL_AUDIT_CHUNK" in line:
            print(" ", line.strip(), flush=True)
        elif "MODEL_AUDIT_RESULT" in line:
            print(" ", line.strip(), flush=True)
            for key, value in re.findall(r"(\w+)=([^\s]+)", line):
                record[key] = value
        elif "Caught error" in line or "Issue recorded" in line:
            print(" ", line.strip(), flush=True)

    if raw_wav.exists():
        subprocess.run(
            ["afconvert", "-f", "WAVE", "-d", "LEI16", str(raw_wav), str(pcm_wav)],
            check=True,
        )
        raw_wav.unlink()
        record["wav"] = str(pcm_wav)
    return record


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Clone the bundled reference voice across Say It models for side-by-side comparison."
    )
    parser.add_argument(
        "--models",
        nargs="+",
        help="Catalog model IDs to test. Defaults to all installed cloning-capable models.",
    )
    parser.add_argument(
        "--models-root",
        type=Path,
        default=default_models_root(),
        help="Directory containing <model-id>/<revision>/ model snapshots.",
    )
    parser.add_argument(
        "--reference",
        type=Path,
        default=DEFAULT_REFERENCE,
        help="Reference WAV file to clone (default: bundled zonos3-mini.wav).",
    )
    parser.add_argument(
        "--transcript",
        type=str,
        default=DEFAULT_TRANSCRIPT_FILE.read_text().strip(),
        help="Exact transcript of the reference WAV.",
    )
    parser.add_argument(
        "--text",
        type=str,
        default=DEFAULT_TEXT,
        help="Target text to synthesize in the cloned voice.",
    )
    parser.add_argument(
        "--language",
        type=str,
        default="en",
        help="Target language code for multilingual models (default: en).",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=REPO_ROOT / "Build" / "VoiceCloningComparison",
        help="Output directory for 16-bit PCM WAV samples and summary.json.",
    )
    parser.add_argument(
        "--derived-data",
        type=Path,
        default=REPO_ROOT / "Build" / "DerivedData-Audit",
        help="Xcode DerivedData directory containing the Release test bundle.",
    )
    parser.add_argument(
        "--source-packages",
        type=Path,
        default=REPO_ROOT / "Build" / "SourcePackages",
        help="Cloned SwiftPM source packages directory.",
    )
    parser.add_argument(
        "--preload",
        action="store_true",
        help="Run preloadModel before synthesis to measure warm speaker-cache performance.",
    )
    parser.add_argument(
        "--build",
        action="store_true",
        help="Build the Release test bundle before running tests.",
    )
    args = parser.parse_args()

    catalog = load_catalog()
    model_ids = args.models or discover_installed_cloning_models(catalog, args.models_root)
    if not model_ids:
        print(
            f"No installed cloning-capable models found in {args.models_root}.",
            file=sys.stderr,
        )
        return 1

    for model_id in model_ids:
        if model_id not in catalog:
            print(f"Unknown model ID: {model_id}", file=sys.stderr)
            return 1
        if not catalog[model_id].get("capabilities", {}).get("voiceCloning"):
            print(f"Model {model_id} does not support voice cloning.", file=sys.stderr)
            return 1

    if args.build:
        build_test_bundle(args.derived_data, args.source_packages)

    products_dir = args.derived_data / "Build" / "Products"
    template = find_template_xctestrun(products_dir)
    args.output_dir.mkdir(parents=True, exist_ok=True)

    results = []
    for model_id in model_ids:
        results.append(
            run_model(
                template=template,
                model_id=model_id,
                entry=catalog[model_id],
                models_root=args.models_root,
                reference=args.reference.resolve(),
                transcript=args.transcript,
                text=args.text,
                language=args.language,
                output_dir=args.output_dir,
                preload=args.preload,
            )
        )

    summary_path = args.output_dir / "summary.json"
    summary_path.write_text(json.dumps(results, indent=2))

    print("\n=== Voice Cloning Comparison ===", flush=True)
    print(f"Reference: {args.reference}")
    print(f"{'Status':6s} {'Model':28s} {'Dur(s)':>7s} {'Gen(s)':>7s} {'RTF':>7s} {'First(s)':>9s} {'RMS':>7s}")
    failures = 0
    for row in results:
        status = "PASS" if row["passed"] else "FAIL"
        if not row["passed"]:
            failures += 1
        dur = f"{float(row['duration']):.2f}" if "duration" in row else "-"
        gen = f"{float(row['elapsed']):.2f}" if "elapsed" in row else "-"
        rtf = f"{float(row['rtf']):.3f}" if "rtf" in row else "-"
        first = f"{float(row['firstAudio']):.2f}" if "firstAudio" in row else "-"
        rms = f"{float(row['rms']):.3f}" if "rms" in row else "-"
        print(f"{status:6s} {str(row['model']):28s} {dur:>7s} {gen:>7s} {rtf:>7s} {first:>9s} {rms:>7s}")
    print(f"\nSummary written to: {summary_path}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
