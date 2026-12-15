"""LB-015: learned road-cost (travel-time) model on Porto taxi trips."""
import importlib.util
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def stage0(name):
    """Import an LB-004 script (scripts/stage0/lb-004/<name>.py) so we reuse its exact logic."""
    p = ROOT / "scripts" / "stage0" / "lb-004" / f"{name}.py"
    spec = importlib.util.spec_from_file_location(f"lb004_{name}", p)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod
