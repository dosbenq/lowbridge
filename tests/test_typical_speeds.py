"""NAV-3: the committed typical-speed table is what its script computes from the committed public sources."""
import importlib.util
import json
from pathlib import Path

HERE = Path(__file__).resolve().parents[1] / "ml/typical"
spec = importlib.util.spec_from_file_location("typical_speeds", HERE / "typical_speeds.py")
ts = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ts)


def test_table_is_reproducible(tmp_path):
    ts.main(out_path=tmp_path / "t.json")
    assert json.loads((tmp_path / "t.json").read_text()) == json.loads((HERE / "us_typical_speeds.json").read_text())


def test_table_is_plausible_and_town_is_never_faster_than_country():
    t = json.loads((HERE / "us_typical_speeds.json").read_text())
    for c, f in t["urban_time_factor"].items():
        assert 0.8 < f < 2 and f >= t["rural_time_factor"].get(c, 0), c
    for day in ("weekday", "weekend"):
        for v in t["day_profile"][day].values():
            assert len(v) == 24 and all(0.6 < x < 1.6 for x in v)
    street = t["day_profile"]["weekday"]["street"]
    assert street[16] > street[11] > street[3]  # evening peak, midday, night


def test_no_yardstick_data_in_the_inputs():
    assert "tomtom" not in ((HERE / "sources.json").read_text() + (HERE / "network.json").read_text()).lower()
