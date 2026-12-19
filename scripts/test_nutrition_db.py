#!/usr/bin/env python3
"""Verification tests for Resources/nutrition_reference.sqlite."""

from __future__ import annotations

import json
import sqlite3
from pathlib import Path

DB_PATH = Path(__file__).resolve().parent.parent / "Resources" / "nutrition_reference.sqlite"


def run_tests() -> None:
    assert DB_PATH.exists(), f"Missing DB: {DB_PATH}"
    conn = sqlite3.connect(str(DB_PATH))
    conn.row_factory = sqlite3.Row

    total = conn.execute("SELECT COUNT(*) FROM ref_foods").fetchone()[0]
    assert total >= 2000, f"Expected >= 2000 foods, got {total}"

    by_source = dict(conn.execute("SELECT source_db, COUNT(*) FROM ref_foods GROUP BY source_db").fetchall())
    assert by_source.get("indb", 0) >= 1000, f"INDB count too low: {by_source}"
    assert by_source.get("ch_fsvo", 0) >= 950, f"Swiss FSVO count too low: {by_source}"

    # Verify FTS5 queries across Indian, Swiss (EN/DE), and curated foods
    def search(query: str, exclude_non_veg: bool = True):
        sql = """
            SELECT f.id, f.source_db, f.name, f.diet_flag, f.kcal_per_100g, f.nutrients_json, f.servings_json
            FROM ref_foods_fts fts
            JOIN ref_foods f ON f.rowid = fts.rowid
            WHERE ref_foods_fts MATCH ?
        """
        params = [query]
        if exclude_non_veg:
            sql += " AND f.diet_flag != 'non_veg'"
        sql += " ORDER BY bm25(ref_foods_fts) LIMIT 5"
        return conn.execute(sql, params).fetchall()

    # 1. Indian dishes
    dal_hits = search("dal")
    assert dal_hits, "No FTS matches for 'dal'"
    roti_hits = search("roti")
    assert roti_hits, "No FTS matches for 'roti'"

    # 2. Swiss German & English foods (including umlaut / diacritic normalization)
    vollmilch_hits = search("Vollmilch")
    assert vollmilch_hits, "No FTS matches for 'Vollmilch'"
    croissant_hits = search("croissant")
    assert croissant_hits, "No FTS matches for 'croissant'"
    assert all(r["diet_flag"] != "non_veg" for r in croissant_hits), "Croissant should be allowed for ovo-lacto veg"

    # 3. Curated staples: ChariTea Red & Pea protein
    charitea = search("charitea")
    assert charitea and charitea[0]["id"] == "curated:charitea_red_330ml"
    servings = json.loads(charitea[0]["servings_json"])
    assert any(s["unit"] == "bottle" and s["grams"] == 330.0 for s in servings)

    pea = search('"pea protein"')
    assert pea, "No FTS matches for 'pea protein'"

    # 4. Strict vegetarian filter excludes chicken/fish/pork while keeping plant alternatives
    veg_chicken_hits = search("chicken", exclude_non_veg=True)
    for row in veg_chicken_hits:
        assert row["diet_flag"] != "non_veg", f"Leaked non-veg item: {row['name']}"

    all_chicken_hits = search("chicken", exclude_non_veg=False)
    assert any(r["diet_flag"] == "non_veg" for r in all_chicken_hits), "Expected meat items tagged as non_veg"

    # 5. Micronutrient JSON schema validation
    sample = conn.execute(
        "SELECT nutrients_json FROM ref_foods WHERE has_micronutrients = 1 LIMIT 20"
    ).fetchall()
    assert len(sample) == 20
    for row in sample:
        data = json.loads(row["nutrients_json"])
        assert "macros" in data and "micros" in data
        for k in ("kcal", "proteinG", "carbsG", "fatG", "fiberG", "sugarG", "saturatedFatG"):
            assert k in data["macros"]
        for k in ("ironMg", "calciumMg", "zincMg", "vitaminB12Ug", "vitaminDUg", "folateUg"):
            assert k in data["micros"]

    print(f"ALL DB TESTS PASSED! Total={total}, by_source={by_source}")
    print("Sample hits:")
    for label, hits in [
        ("dal", dal_hits[:2]),
        ("Vollmilch", vollmilch_hits[:2]),
        ("charitea", charitea[:1]),
        ("pea protein", pea[:2]),
    ]:
        for h in hits:
            print(f"  [{label}] {h['id']} | {h['name']} | {h['kcal_per_100g']:.0f} kcal/100g | diet={h['diet_flag']}")


if __name__ == "__main__":
    run_tests()
