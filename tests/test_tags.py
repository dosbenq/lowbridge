from engine.build import tags as T


def test_limits_round_down():
    assert T.parse_len("12'4\"") == 375          # 375.92 cm
    assert T.parse_len("13 ft") == 396
    assert T.parse_len("3.5") == 350 and T.parse_len("2.3 m") == 230   # float noise must not floor to 229
    assert T.parse_len("none") == 0 and T.parse_len("tall") is None
    assert T.parse_weight("7.5") == 750 and T.parse_weight("10 st") == 907
    assert T.parse_weight("5000 kg") == 500 and T.parse_weight("lots") is None
    # values behind NAV-18 (#340): US short tons and pounds, as posted; a small limit on a motorway is stored like any other
    assert [T.parse_weight(x) for x in ("5 st", "4.5 st", "44000 lbs", "62000 lbs")] == [453, 408, 1995, 2812]


def test_duration():
    assert [T.parse_duration(x) for x in ("1:30", "00:20:30", "PT1H30M", "PT45M", "45", "0:00", "soon", "")] == \
        [5400, 1230, 5400, 2700, 2700, None, None, None]


def test_turn_lanes():
    assert T.parse_turn_lanes("left;through|through|") == (0b11, 0b1, 1 << 10)
    assert T.parse_turn_lanes("weird") == (1 << 15,)


def test_conditions():
    vc, thr, mask, bad = T.parse_condition("(Mo-Fr 07:00-09:00)")
    assert (vc, bad) == (0, 0) and bin(mask).count("1") == 5 * 8
    assert mask >> (0 * 96 + 28) & 1 and not mask >> (0 * 96 + 27) & 1 and not mask >> (5 * 96 + 28) & 1
    assert T.parse_condition("weight>7.5")[:2] == (1, 750)
    assert T.parse_condition("(axles>3)")[:2] == (5, 3) and T.parse_condition("axles>=4")[:2] == (5, 3)
    assert T.parse_condition("axles>3 and Mo-Fr 07:00-09:00")[0] == 5
    vc, thr, mask, bad = T.parse_condition("wet")
    assert bad == 1 and mask is None                       # unknown -> always applies
    m = T.parse_time_window("22:00-06:00")                 # overnight runs into next day
    assert m >> (0 * 96 + 95) & 1 and m >> (1 * 96 + 0) & 1 and m >> (6 * 96 + 95) & 1 and m >> (0 * 96 + 0) & 1
    assert T.parse_time_window("07:10-08:50") == T.parse_time_window("07:00-09:00")  # rounded outward
    assert [r.split("@")[0].strip() for r in T.split_rules("no @ (a; b); 10 @ (c)")] == ["no", "10"]


def test_parse_speed_units():
    z = {"de:urban": 50}
    assert T.parse_speed("50") == 50 and T.parse_speed("50 km/h") == 50
    assert round(T.parse_speed("30 mph")) == 48 and round(T.parse_speed("30", bare_mph=True)) == 48
    assert T.parse_speed("30 km/h", bare_mph=True) == 30           # explicit unit beats the country default
    assert round(T.parse_speed("10 knots"), 1) == 18.5
    assert T.parse_speed("DE:urban", zones=z) == 50 and T.parse_speed("DE:urban") is None
    assert T.parse_speed("none") is None and T.parse_speed("DE:motorway", zones=z) is None


def test_school_zone_condition_with_holidays_off():
    from engine.build.tags import parse_condition, parse_time_window
    vc, thr, mask, bad = parse_condition("(Mo-Fr 07:30-08:30, 14:30-15:30; PH off; SH off)")
    assert (vc, bad) == (0, 0) and mask == parse_time_window("Mo-Fr 07:30-08:30,14:30-15:30")


def test_split_lanes():
    S = lambda **kw: T.split_lanes({k.replace("__", ":"): v for k, v in kw.items()})
    assert S(lanes="4") == (2, 2) and S(lanes="2") == (1, 1) and S(lanes="1") == (0, 0) and S() == (0, 0)
    assert S(lanes="5", lanes__forward="2", lanes__backward="3") == (2, 3)
    assert S(lanes="5", lanes__forward="2") == (2, 3) and S(lanes="5", lanes__backward="2") == (3, 2)
    assert S(lanes="3", lanes__forward="1", lanes__both_ways="1") == (1, 1)            # one each way plus centre turn lane
    assert S(lanes="5", lanes__both_ways="1") == (2, 2) and S(lanes="3", lanes__both_ways="1") == (1, 1)
    assert S(lanes="3", lanes__forward="3") == (3, 0) and S(lanes__forward="2") == (2, 0)
    assert S(lanes="5") == (0, 0)                                                      # odd, no evidence
    assert S(lanes="5", turn__lanes__forward="left|through") == (2, 3)
    assert S(lanes="5", turn__lanes__backward="left|through") == (3, 2)
    assert S(lanes="5", turn__lanes__forward="left|through", turn__lanes__backward="through|through|right") == (2, 3)
    assert S(lanes="5", turn__lanes__forward="a|b", turn__lanes__backward="a|b") == (2, 3)   # forward evidence wins on conflict
    assert S(lanes="3", turn__lanes__forward="a|b|c") == (0, 0)                        # no room for the other direction
    assert S(lanes="4", turn__lanes__forward="a|b|c") == (2, 2)                        # even total: wiki default, no override
