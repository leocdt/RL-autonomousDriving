from autodrive import memory


def test_never_starts_more_than_memory_allows(monkeypatch):
    monkeypatch.setattr(memory, "available_gb", lambda: 10.0)
    assert memory.workers(10, 1.8) == 3 and memory.workers(2, 1.8) == 2
    monkeypatch.setattr(memory, "available_gb", lambda: 2.0)
    assert memory.workers(10, 1.8) == 1                        # jamais zéro
