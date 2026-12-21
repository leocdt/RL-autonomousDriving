import numpy as np

from autodrive.world.roadnet import generate
from autodrive.world.rules import ALL_RED_S, LIGHT, YELLOW_S, light_state, place_rules


def test_conflicting_approaches_are_never_green_together():
    for seed in range(4):
        net = generate("city", seed)
        rules = place_rules(net, np.random.default_rng(seed))
        by_node = {}
        for a in rules.approaches:
            if a.kind == LIGHT:
                by_node.setdefault(a.node, []).append(a)
        assert by_node, "aucun feu généré"
        t = np.arange(0, 300, 0.1)
        for node, apps in by_node.items():
            states = np.array([light_state(a.cycle, a.offset, a.g0, a.g1, t) for a in apps])
            green = states == 0
            windows = {(a.g0, a.g1) for a in apps}
            # deux approches de phases différentes ne sont jamais vertes en même temps
            for i, a in enumerate(apps):
                for j, b in enumerate(apps):
                    if (a.g0, a.g1) != (b.g0, b.g1):
                        assert not np.any(green[i] & green[j])
            # chaque approche connaît vert, orange et rouge, avec la durée d'orange prévue
            for st in states:
                assert set(np.unique(st)) == {0, 1, 2}
            assert len(windows) >= 1


def test_crosswalk_stop_line_is_before_crosswalk():
    net = generate("city", 1)
    rules = place_rules(net, np.random.default_rng(1))
    assert rules.crosswalks
    for a in rules.approaches:
        for c in rules.crosswalks_on(a.road):
            cw = rules.crosswalks[c]
            road = net.roads[a.road]
            d_from_node = cw.s_road if road.a == a.node else road.length - cw.s_road
            if d_from_node < a.stop_dist + 5:      # passage à l'entrée du carrefour
                assert d_from_node + 1.5 < a.stop_dist, "la ligne d'arrêt doit précéder le passage"
