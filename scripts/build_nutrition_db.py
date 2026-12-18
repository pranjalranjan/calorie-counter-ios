#!/usr/bin/env python3
"""
Builds the bundled on-device SQLite reference nutrition database:
  Resources/nutrition_reference.sqlite

Sources compiled (all open-access / free for reuse with attribution):
  1. Indian Nutrient Databank (INDB, based on ICMR-NIN IFCT 2017)
     - 1,014 common Indian recipes with per-100g macros, micronutrients, and serving sizes.
     - Repo: https://github.com/lindsayjaacks/Indian-Nutrient-Databank-INDB-
  2. Swiss Food Composition Database (FSVO / BLV, naehrwertdaten.ch)
     - ~999 Swiss generic foodstuffs in EN/DE/FR/IT with per-100g macros & micronutrients.
     - Repo: https://github.com/foodopendata/food-composition-ch
  3. Curated Vegetarian & Swiss/Indian Everyday Staples
     - High-frequency items (pea protein, soya chunks, Planted, paneer, oils, ChariTea Red 330ml)
       that bridge common gaps between raw composition tables and modern daily eating.

Usage:
  python3 scripts/build_nutrition_db.py
  python3 scripts/build_nutrition_db.py --fetch   # re-downloads raw files via gh/curl if missing
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import sqlite3
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = REPO_ROOT / "data" / "raw"
OUT_DB = REPO_ROOT / "Resources" / "nutrition_reference.sqlite"

# Strict non-vegetarian keyword patterns (word-boundary matched, avoiding plant-based false positives)
PLANT_EXEMPT_PATTERN = re.compile(
    r"\b(planted\.[a-z]+|(?:plant[- ]?based|vegan|vegetarian|veggie|mock|meatless|meat[- ]?free)\s+[a-z]+|"
    r"quorn|soy|soya|tofu|seitan|jackfruit|eggplant|chickpea|chickpeas|pea protein|"
    r"nutmeg|butter|buttermilk|peanut butter|almond butter|coconut meat|sweetmeat|"
    r"pumpkin|beefsteak tomato)\b",
    re.IGNORECASE,
)

NON_VEG_PATTERN = re.compile(
    r"\b(chicken|poultry|turkey|duck|goose|quail|beef|veal|pork|bacon|ham|prosciutto|"
    r"salami|pepperoni|chorizo|sausage|bratwurst|cervelat|wienerli|fleisch|poulet|"
    r"rind|kalb|schwein|lamm|lamb|mutton|goat meat|gosht|keema|kheema|nihari|haleem|"
    r"fish|salmon|lachs|tuna|thunfisch|cod|trout|forelle|mackerel|sardine|anchovy|"
    r"herring|haddock|tilapia|rohu|hilsa|pomfret|surmai|bhetki|prawn|prawns|shrimp|"
    r"krevetten|garnelen|crab|lobster|oyster|mussel|clam|squid|calamari|octopus|"
    r"seafood|meeresfrüchte|fisch|geflügel|wurst|schinken|speck|gelatin|gelatine|"
    r"lard|schmalz|tallow|venison|deer|rabbit|liver|kidney|brain|sweetbread|offal|"
    r"bone broth|meat|meats|meatball|meatballs|meatloaf|bolognese|carbonara|"
    r"shammi kebab|seekh kebab|rogan josh|biryani.*chicken|"
    r"biryani.*mutton|biryani.*fish|biryani.*prawn)\b",
    re.IGNORECASE,
)

EGG_PATTERN = re.compile(
    r"\b(egg|eggs|ei|eier|oeuf|oeufs|uova|omelette|omelet|frittata|scrambled|"
    r"bhurji.*egg|egg.*bhurji|egg curry|mayonnaise|mayo|meringue|tiramisu|"
    r"croissant|gipfeli|brioche|quiche|carbonara|custard|cake|kuchen|torte|muffin|"
    r"waffle|pancake|crepe|crêpe|spätzli|spätzle|eierteigwaren)\b",
    re.IGNORECASE,
)

SWISS_NON_VEG_CATEGORIES = (
    "fleisch",
    "meat",
    "fisch",
    "fish",
    "geflügel",
    "poultry",
    "wurstwaren",
    "charcuterie",
    "meeresfrüchte",
    "seafood",
    "tierische fette",
)


def classify_diet_flag(name: str, category: str = "", aliases: str = "") -> str:
    combined = f"{name} {category} {aliases}".strip()
    cat_lower = category.lower()

    if any(tok in cat_lower for tok in SWISS_NON_VEG_CATEGORIES):
        # Allow dairy/butter/ghee even if under animal fats (word-boundary to avoid German 'Milken' = sweetbread)
        if re.search(r"\b(butter|ghee|butterschmalz|milk|milch|cream|rahm|cheese|käse)\b", combined, re.IGNORECASE):
            if not re.search(r"\b(veal|kalb|beef|rind|pork|schwein|chicken|poulet|sweetbread|offal)\b", combined, re.IGNORECASE):
                return "vegetarian"
        if not PLANT_EXEMPT_PATTERN.search(combined):
            return "non_veg"

    # Strip known plant-exempt phrases before scanning for meat/fish
    scrubbed = PLANT_EXEMPT_PATTERN.sub(" ", combined)
    if NON_VEG_PATTERN.search(scrubbed):
        return "non_veg"

    if EGG_PATTERN.search(combined) and "eggplant" not in combined.lower():
        return "ovo_vegetarian"

    return "vegetarian"


def parse_float(val: Any) -> Optional[float]:
    if val is None:
        return None
    s = str(val).strip()
    if not s or s.lower() in ("n.a.", "na", "null", "none", "-", "nd"):
        return None
    if s.lower() in ("tr", "trace", "<0.1", "<0.01", "<0.5", "<1"):
        return 0.0
    s = s.replace(",", ".")
    if s.startswith("<"):
        s = s[1:].strip()
    try:
        v = float(s)
        return round(v, 4) if v >= 0 else None
    except ValueError:
        return None


def read_xlsx(path: Path) -> List[Dict[str, Optional[str]]]:
    """Zero-dependency XLSX reader for sheet1 using stdlib zipfile + ElementTree."""
    ns = {"a": "http://schemas.openxmlformats.org/spreadsheetml/2006/main"}
    with zipfile.ZipFile(path) as zf:
        shared: List[str] = []
        if "xl/sharedStrings.xml" in zf.namelist():
            sroot = ET.fromstring(zf.read("xl/sharedStrings.xml"))
            for si in sroot.findall("a:si", ns):
                shared.append("".join(t.text or "" for t in si.findall(".//a:t", ns)))

        sheet_root = ET.fromstring(zf.read("xl/worksheets/sheet1.xml"))
        xml_rows = sheet_root.findall(".//a:sheetData/a:row", ns)
        if not xml_rows:
            return []

        def extract_row(r_el: ET.Element) -> Dict[str, Optional[str]]:
            out: Dict[str, Optional[str]] = {}
            for c in r_el.findall("a:c", ns):
                ref = c.attrib.get("r", "")
                col = "".join(ch for ch in ref if ch.isalpha())
                ctype = c.attrib.get("t")
                v_el = c.find("a:v", ns)
                is_el = c.find("a:is", ns)
                val: Optional[str] = None
                if ctype == "s" and v_el is not None and v_el.text is not None:
                    val = shared[int(v_el.text)]
                elif ctype == "inlineStr" and is_el is not None:
                    val = "".join(t.text or "" for t in is_el.findall(".//a:t", ns))
                elif v_el is not None:
                    val = v_el.text
                out[col] = val
            return out

        header_map = extract_row(xml_rows[0])
        records: List[Dict[str, Optional[str]]] = []
        for r_el in xml_rows[1:]:
            raw = extract_row(r_el)
            rec: Dict[str, Optional[str]] = {}
            for col, hname in header_map.items():
                if hname:
                    rec[hname.strip()] = raw.get(col)
            if any(v is not None and str(v).strip() != "" for v in rec.values()):
                records.append(rec)
        return records


def build_nutrients_json(
    kcal: Optional[float],
    protein_g: Optional[float],
    carbs_g: Optional[float],
    fat_g: Optional[float],
    fiber_g: Optional[float],
    sugar_g: Optional[float],
    saturated_fat_g: Optional[float],
    iron_mg: Optional[float],
    calcium_mg: Optional[float],
    zinc_mg: Optional[float],
    magnesium_mg: Optional[float],
    potassium_mg: Optional[float],
    sodium_mg: Optional[float],
    vitamin_b12_ug: Optional[float],
    vitamin_d_ug: Optional[float],
    folate_ug: Optional[float],
    vitamin_c_mg: Optional[float],
    vitamin_a_ug: Optional[float],
) -> Tuple[Dict[str, Any], bool]:
    micros = {
        "ironMg": iron_mg,
        "calciumMg": calcium_mg,
        "zincMg": zinc_mg,
        "magnesiumMg": magnesium_mg,
        "potassiumMg": potassium_mg,
        "sodiumMg": sodium_mg,
        "vitaminB12Ug": vitamin_b12_ug,
        "vitaminDUg": vitamin_d_ug,
        "folateUg": folate_ug,
        "vitaminCMg": vitamin_c_mg,
        "vitaminAUg": vitamin_a_ug,
    }
    present_micros = sum(1 for v in micros.values() if v is not None)
    has_micros = present_micros >= 3
    payload = {
        "macros": {
            "kcal": kcal or 0.0,
            "proteinG": protein_g or 0.0,
            "carbsG": carbs_g or 0.0,
            "fatG": fat_g or 0.0,
            "fiberG": fiber_g or 0.0,
            "sugarG": sugar_g or 0.0,
            "saturatedFatG": saturated_fat_g or 0.0,
        },
        "micros": micros,
    }
    return payload, has_micros


def load_indb_items(indb_path: Path) -> List[Dict[str, Any]]:
    rows = read_xlsx(indb_path)
    items: List[Dict[str, Any]] = []
    for row in rows:
        code = (row.get("food_code") or "").strip()
        name = (row.get("food_name") or "").strip()
        if not code or not name:
            continue

        kcal = parse_float(row.get("energy_kcal"))
        if kcal is None:
            continue

        sfa_mg = parse_float(row.get("sfa_mg"))
        sat_fat_g = round(sfa_mg / 1000.0, 4) if sfa_mg is not None else None

        vit_d2 = parse_float(row.get("vitd2_ug"))
        vit_d3 = parse_float(row.get("vitd3_ug"))
        vit_d = None
        if vit_d2 is not None or vit_d3 is not None:
            vit_d = round((vit_d2 or 0.0) + (vit_d3 or 0.0), 4)

        folate = parse_float(row.get("folate_ug"))
        if folate is None:
            folate = parse_float(row.get("vitb9_ug"))

        nutrients, has_micros = build_nutrients_json(
            kcal=kcal,
            protein_g=parse_float(row.get("protein_g")),
            carbs_g=parse_float(row.get("carb_g")),
            fat_g=parse_float(row.get("fat_g")),
            fiber_g=parse_float(row.get("fibre_g")),
            sugar_g=parse_float(row.get("freesugar_g")),
            saturated_fat_g=sat_fat_g,
            iron_mg=parse_float(row.get("iron_mg")),
            calcium_mg=parse_float(row.get("calcium_mg")),
            zinc_mg=parse_float(row.get("zinc_mg")),
            magnesium_mg=parse_float(row.get("magnesium_mg")),
            potassium_mg=parse_float(row.get("potassium_mg")),
            sodium_mg=parse_float(row.get("sodium_mg")),
            vitamin_b12_ug=None,  # INDB 2024 does not include a separate B12 column
            vitamin_d_ug=vit_d,
            folate_ug=folate,
            vitamin_c_mg=parse_float(row.get("vitc_mg")),
            vitamin_a_ug=parse_float(row.get("vita_ug")),
        )

        # Derive authentic Indian serving size grams from unit_serving_energy_kcal / energy_kcal
        servings: List[Dict[str, Any]] = [{"label": "100 g", "unit": "g", "grams": 100.0}]
        serving_unit = (row.get("servings_unit") or "").strip()
        unit_kcal = parse_float(row.get("unit_serving_energy_kcal"))
        if serving_unit and unit_kcal and kcal > 0:
            est_grams = round((unit_kcal / kcal) * 100.0, 1)
            if 5.0 <= est_grams <= 1500.0:
                servings.insert(
                    0,
                    {
                        "label": f"1 {serving_unit} (~{int(round(est_grams))} g)",
                        "unit": serving_unit.lower(),
                        "grams": est_grams,
                    },
                )

        # Extract parenthetical Hindi/regional name as searchable alias
        aliases_list: List[str] = []
        paren_matches = re.findall(r"\(([^)]+)\)", name)
        for m in paren_matches:
            aliases_list.append(m.strip())
        aliases = ", ".join(dict.fromkeys(aliases_list))

        diet_flag = classify_diet_flag(name=name, category="Indian recipe", aliases=aliases)

        items.append(
            {
                "id": f"indb:{code}",
                "source_db": "indb",
                "name": name,
                "aliases": aliases,
                "category": "Indian Dish",
                "country": "IN",
                "diet_flag": diet_flag,
                "kcal_per_100g": nutrients["macros"]["kcal"],
                "protein_per_100g": nutrients["macros"]["proteinG"],
                "carbs_per_100g": nutrients["macros"]["carbsG"],
                "fat_per_100g": nutrients["macros"]["fatG"],
                "fiber_per_100g": nutrients["macros"]["fiberG"],
                "has_micronutrients": 1 if has_micros else 0,
                "nutrients_json": json.dumps(nutrients, separators=(",", ":")),
                "servings_json": json.dumps(servings, separators=(",", ":")),
                "source_url": "https://www.anuvaad.org.in/indian-nutrient-databank/",
            }
        )
    return items


def load_swiss_fsvo_items(csv_path: Path) -> List[Dict[str, Any]]:
    items: List[Dict[str, Any]] = []
    with open(csv_path, encoding="utf-8-sig", newline="") as f:
        reader = csv.reader(f)
        headers = next(reader)

        # Build column index map for the first occurrence of each named nutrient column
        col_idx: Dict[str, int] = {}
        for i, h in enumerate(headers):
            key = h.strip().lower()
            if key not in col_idx:
                col_idx[key] = i

        def get_val(row: List[str], key: str) -> Optional[str]:
            idx = col_idx.get(key)
            if idx is None or idx >= len(row):
                return None
            return row[idx].strip()

        for row in reader:
            fid = get_val(row, "id")
            name_en = get_val(row, "name e") or ""
            name_de = get_val(row, "name d") or ""
            name_fr = get_val(row, "name f") or ""
            name_it = get_val(row, "name i") or ""
            primary_name = name_en or name_de
            if not fid or not primary_name:
                continue

            kcal = parse_float(get_val(row, "energy kcal"))
            if kcal is None:
                continue

            syn_en = get_val(row, "synonyms e") or ""
            syn_de = get_val(row, "synonyms d") or ""
            cat_en = get_val(row, "category e") or ""
            cat_de = get_val(row, "category d") or ""

            alias_parts = [
                p.strip()
                for p in [name_de, syn_en, syn_de, name_fr, name_it]
                if p and p.strip() and p.strip().lower() != primary_name.lower()
            ]
            aliases = ", ".join(dict.fromkeys(alias_parts))

            nutrients, has_micros = build_nutrients_json(
                kcal=kcal,
                protein_g=parse_float(get_val(row, "protein")),
                carbs_g=parse_float(get_val(row, "carbohydrates, available")),
                fat_g=parse_float(get_val(row, "fat, total")),
                fiber_g=parse_float(get_val(row, "dietary fibres")),
                sugar_g=parse_float(get_val(row, "sugars")),
                saturated_fat_g=parse_float(get_val(row, "fatty acids, saturated")),
                iron_mg=parse_float(get_val(row, "iron (fe)")),
                calcium_mg=parse_float(get_val(row, "calcium (ca)")),
                zinc_mg=parse_float(get_val(row, "zinc (zn)")),
                magnesium_mg=parse_float(get_val(row, "magnesium (mg)")),
                potassium_mg=parse_float(get_val(row, "potassium (k)")),
                sodium_mg=parse_float(get_val(row, "sodium (na)")),
                vitamin_b12_ug=parse_float(get_val(row, "vitamin b12 (cobalamin)")),
                vitamin_d_ug=parse_float(get_val(row, "vitamin d (calciferol)")),
                folate_ug=parse_float(get_val(row, "folate")),
                vitamin_c_mg=parse_float(get_val(row, "vitamin c (ascorbic acid)")),
                vitamin_a_ug=parse_float(get_val(row, "vitamin a activity")),
            )

            servings: List[Dict[str, Any]] = [{"label": "100 g", "unit": "g", "grams": 100.0}]
            cat_lower = f"{cat_en} {cat_de}".lower()
            if any(k in cat_lower for k in ("beverage", "milk", "drink", "getränke", "milch")):
                servings.insert(0, {"label": "1 glass (250 ml)", "unit": "ml", "grams": 250.0})
            elif any(k in cat_lower for k in ("oil", "fat", "öl", "fett")):
                servings.insert(0, {"label": "1 tbsp (14 g)", "unit": "tbsp", "grams": 14.0})
                servings.insert(0, {"label": "1 tsp (5 g)", "unit": "tsp", "grams": 5.0})

            diet_flag = classify_diet_flag(
                name=primary_name, category=f"{cat_en} {cat_de}", aliases=aliases
            )

            items.append(
                {
                    "id": f"ch_fsvo:{fid}",
                    "source_db": "ch_fsvo",
                    "name": primary_name,
                    "aliases": aliases,
                    "category": cat_en or cat_de or "Swiss Food",
                    "country": "CH",
                    "diet_flag": diet_flag,
                    "kcal_per_100g": nutrients["macros"]["kcal"],
                    "protein_per_100g": nutrients["macros"]["proteinG"],
                    "carbs_per_100g": nutrients["macros"]["carbsG"],
                    "fat_per_100g": nutrients["macros"]["fatG"],
                    "fiber_per_100g": nutrients["macros"]["fiberG"],
                    "has_micronutrients": 1 if has_micros else 0,
                    "nutrients_json": json.dumps(nutrients, separators=(",", ":")),
                    "servings_json": json.dumps(servings, separators=(",", ":")),
                    "source_url": "https://naehrwertdaten.ch/en/",
                }
            )
    return items


def load_curated_staples() -> List[Dict[str, Any]]:
    """Curated vegetarian protein, Swiss retail, and Indian cooking staples with verified standard values."""
    raw_staples = [
        {
            "id": "curated:pea_protein_isolate",
            "name": "Pea protein isolate powder (unflavored)",
            "aliases": "pea protein, Erbsenprotein, pea protein shake, vegan protein powder",
            "category": "Plant Protein",
            "country": "CH",
            "diet_flag": "vegetarian",
            "nutrients": dict(
                kcal=380, protein_g=80.0, carbs_g=5.0, fat_g=4.5, fiber_g=3.0, sugar_g=0.5,
                saturated_fat_g=1.0, iron_mg=25.0, calcium_mg=110.0, zinc_mg=4.5,
                magnesium_mg=75.0, potassium_mg=320.0, sodium_mg=950.0,
                vitamin_b12_ug=0.0, vitamin_d_ug=0.0, folate_ug=35.0, vitamin_c_mg=0.0, vitamin_a_ug=0.0,
            ),
            "servings": [
                {"label": "1 scoop (30 g)", "unit": "scoop", "grams": 30.0},
                {"label": "100 g", "unit": "g", "grams": 100.0},
            ],
            "source_url": "https://fdc.nal.usda.gov/",
        },
        {
            "id": "curated:pea_protein_chunks_cooked",
            "name": "Pea protein chunks / textured pea protein (cooked)",
            "aliases": "pea protein, textured pea protein, Erbsenprotein Geschnetzeltes, planted.chicken, vegan chunks",
            "category": "Plant Protein",
            "country": "CH",
            "diet_flag": "vegetarian",
            "nutrients": dict(
                kcal=152, protein_g=24.0, carbs_g=3.5, fat_g=3.8, fiber_g=4.5, sugar_g=0.6,
                saturated_fat_g=0.5, iron_mg=4.2, calcium_mg=45.0, zinc_mg=2.1,
                magnesium_mg=40.0, potassium_mg=210.0, sodium_mg=380.0,
                vitamin_b12_ug=2.0, vitamin_d_ug=0.0, folate_ug=25.0, vitamin_c_mg=0.0, vitamin_a_ug=0.0,
            ),
            "servings": [
                {"label": "1 portion (100 g)", "unit": "g", "grams": 100.0},
                {"label": "1 pack (160 g)", "unit": "pack", "grams": 160.0},
            ],
            "source_url": "https://world.openfoodfacts.org/",
        },
        {
            "id": "curated:soya_chunks_cooked",
            "name": "Soya chunks / TVP (boiled & squeezed)",
            "aliases": "soy chunks, meal maker, nutrela, soya badi, textured vegetable protein",
            "category": "Plant Protein",
            "country": "IN",
            "diet_flag": "vegetarian",
            "nutrients": dict(
                kcal=115, protein_g=17.5, carbs_g=11.0, fat_g=0.3, fiber_g=4.3, sugar_g=1.0,
                saturated_fat_g=0.05, iron_mg=6.5, calcium_mg=115.0, zinc_mg=1.6,
                magnesium_mg=95.0, potassium_mg=600.0, sodium_mg=12.0,
                vitamin_b12_ug=0.0, vitamin_d_ug=0.0, folate_ug=100.0, vitamin_c_mg=0.0, vitamin_a_ug=0.0,
            ),
            "servings": [
                {"label": "1 katori cooked (100 g)", "unit": "katori", "grams": 100.0},
                {"label": "100 g", "unit": "g", "grams": 100.0},
            ],
            "source_url": "https://www.anuvaad.org.in/indian-nutrient-databank/",
        },
        {
            "id": "curated:paneer_eu_storebought",
            "name": "Paneer (fresh Indian cottage cheese, full-fat)",
            "aliases": "paneer, cottage cheese indian, Panir",
            "category": "Dairy",
            "country": "CH",
            "diet_flag": "vegetarian",
            "nutrients": dict(
                kcal=296, protein_g=18.3, carbs_g=3.6, fat_g=23.2, fiber_g=0.0, sugar_g=2.5,
                saturated_fat_g=14.8, iron_mg=0.3, calcium_mg=480.0, zinc_mg=2.6,
                magnesium_mg=24.0, potassium_mg=110.0, sodium_mg=22.0,
                vitamin_b12_ug=0.8, vitamin_d_ug=0.2, folate_ug=18.0, vitamin_c_mg=0.0, vitamin_a_ug=210.0,
            ),
            "servings": [
                {"label": "1 portion (100 g)", "unit": "g", "grams": 100.0},
                {"label": "5 cubes (50 g)", "unit": "piece", "grams": 50.0},
            ],
            "source_url": "https://www.anuvaad.org.in/indian-nutrient-databank/",
        },
        {
            "id": "curated:charitea_red_330ml",
            "name": "ChariTea Red (Organic Rooibos Iced Tea)",
            "aliases": "charitea red, charitea red bottle, charitea rooibos, organic iced tea",
            "category": "Packaged Beverage",
            "country": "CH",
            "diet_flag": "vegetarian",
            "nutrients": dict(
                kcal=18, protein_g=0.0, carbs_g=4.3, fat_g=0.0, fiber_g=0.0, sugar_g=4.3,
                saturated_fat_g=0.0, iron_mg=None, calcium_mg=None, zinc_mg=None,
                magnesium_mg=None, potassium_mg=None, sodium_mg=4.0,
                vitamin_b12_ug=None, vitamin_d_ug=None, folate_ug=None, vitamin_c_mg=None, vitamin_a_ug=None,
            ),
            "servings": [
                {"label": "1 bottle (330 ml)", "unit": "bottle", "grams": 330.0},
                {"label": "Half bottle (165 ml)", "unit": "ml", "grams": 165.0},
                {"label": "100 ml", "unit": "ml", "grams": 100.0},
            ],
            "source_url": "https://world.openfoodfacts.org/product/42201885/charitea-red",
        },
        {
            "id": "curated:homemade_phulka_roti",
            "name": "Homemade Whole Wheat Roti / Phulka (without ghee)",
            "aliases": "roti, phulka, chapati, chapatti, atta roti",
            "category": "Indian Bread",
            "country": "IN",
            "diet_flag": "vegetarian",
            "nutrients": dict(
                kcal=264, protein_g=8.5, carbs_g=53.0, fat_g=1.4, fiber_g=7.2, sugar_g=1.1,
                saturated_fat_g=0.25, iron_mg=3.2, calcium_mg=32.0, zinc_mg=2.1,
                magnesium_mg=92.0, potassium_mg=280.0, sodium_mg=180.0,
                vitamin_b12_ug=0.0, vitamin_d_ug=0.0, folate_ug=28.0, vitamin_c_mg=0.0, vitamin_a_ug=0.0,
            ),
            "servings": [
                {"label": "1 medium roti (35 g)", "unit": "roti", "grams": 35.0},
                {"label": "1 large roti (45 g)", "unit": "roti", "grams": 45.0},
                {"label": "100 g", "unit": "g", "grams": 100.0},
            ],
            "source_url": "https://www.anuvaad.org.in/indian-nutrient-databank/",
        },
        {
            "id": "curated:ghee_clarified_butter",
            "name": "Ghee (Clarified Butter)",
            "aliases": "desi ghee, clarified butter, Bratbutter",
            "category": "Fats & Oils",
            "country": "IN",
            "diet_flag": "vegetarian",
            "nutrients": dict(
                kcal=900, protein_g=0.0, carbs_g=0.0, fat_g=99.8, fiber_g=0.0, sugar_g=0.0,
                saturated_fat_g=62.0, iron_mg=0.0, calcium_mg=4.0, zinc_mg=0.0,
                magnesium_mg=0.0, potassium_mg=5.0, sodium_mg=2.0,
                vitamin_b12_ug=0.0, vitamin_d_ug=1.5, folate_ug=0.0, vitamin_c_mg=0.0, vitamin_a_ug=840.0,
            ),
            "servings": [
                {"label": "1 tsp (5 g)", "unit": "tsp", "grams": 5.0},
                {"label": "1 tbsp (14 g)", "unit": "tbsp", "grams": 14.0},
                {"label": "100 g", "unit": "g", "grams": 100.0},
            ],
            "source_url": "https://www.anuvaad.org.in/indian-nutrient-databank/",
        },
    ]

    items: List[Dict[str, Any]] = []
    for s in raw_staples:
        nutrients, has_micros = build_nutrients_json(**s["nutrients"])
        items.append(
            {
                "id": s["id"],
                "source_db": "curated",
                "name": s["name"],
                "aliases": s["aliases"],
                "category": s["category"],
                "country": s["country"],
                "diet_flag": s["diet_flag"],
                "kcal_per_100g": nutrients["macros"]["kcal"],
                "protein_per_100g": nutrients["macros"]["proteinG"],
                "carbs_per_100g": nutrients["macros"]["carbsG"],
                "fat_per_100g": nutrients["macros"]["fatG"],
                "fiber_per_100g": nutrients["macros"]["fiberG"],
                "has_micronutrients": 1 if has_micros else 0,
                "nutrients_json": json.dumps(nutrients, separators=(",", ":")),
                "servings_json": json.dumps(s["servings"], separators=(",", ":")),
                "source_url": s["source_url"],
            }
        )
    return items


def fetch_raw_datasets() -> None:
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    downloads = [
        (
            RAW_DIR / "INDB.xlsx",
            "repos/lindsayjaacks/Indian-Nutrient-Databank-INDB-/contents/INDB.xlsx",
        ),
        (
            RAW_DIR / "swiss_generic_foods.csv",
            "repos/foodopendata/food-composition-ch/contents/data/generic-foods.csv",
        ),
    ]
    for dest, api_path in downloads:
        if dest.exists() and dest.stat().st_size > 1000:
            continue
        print(f"Fetching {dest.name} via gh api...")
        with open(dest, "wb") as out:
            subprocess.run(
                ["gh", "api", api_path, "-H", "Accept: application/vnd.github.raw"],
                stdout=out,
                check=True,
            )


def build_sqlite(items: List[Dict[str, Any]], out_path: Path) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if out_path.exists():
        out_path.unlink()

    conn = sqlite3.connect(str(out_path))
    try:
        conn.execute("PRAGMA journal_mode=OFF;")
        conn.execute("PRAGMA synchronous=OFF;")
        conn.execute("PRAGMA page_size=4096;")

        conn.executescript(
            """
            CREATE TABLE ref_foods (
                id TEXT PRIMARY KEY,
                source_db TEXT NOT NULL,
                name TEXT NOT NULL,
                aliases TEXT NOT NULL DEFAULT '',
                category TEXT NOT NULL DEFAULT '',
                country TEXT NOT NULL,
                diet_flag TEXT NOT NULL,
                kcal_per_100g REAL NOT NULL,
                protein_per_100g REAL NOT NULL,
                carbs_per_100g REAL NOT NULL,
                fat_per_100g REAL NOT NULL,
                fiber_per_100g REAL NOT NULL,
                has_micronutrients INTEGER NOT NULL DEFAULT 0,
                nutrients_json TEXT NOT NULL,
                servings_json TEXT NOT NULL,
                source_url TEXT NOT NULL
            );

            CREATE INDEX idx_ref_foods_source ON ref_foods(source_db);
            CREATE INDEX idx_ref_foods_country_diet ON ref_foods(country, diet_flag);

            CREATE VIRTUAL TABLE ref_foods_fts USING fts5(
                name,
                aliases,
                category,
                content='ref_foods',
                content_rowid='rowid',
                tokenize='unicode61 remove_diacritics 2'
            );

            CREATE TABLE db_metadata (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            """
        )

        conn.executemany(
            """
            INSERT INTO ref_foods (
                id, source_db, name, aliases, category, country, diet_flag,
                kcal_per_100g, protein_per_100g, carbs_per_100g, fat_per_100g, fiber_per_100g,
                has_micronutrients, nutrients_json, servings_json, source_url
            ) VALUES (
                :id, :source_db, :name, :aliases, :category, :country, :diet_flag,
                :kcal_per_100g, :protein_per_100g, :carbs_per_100g, :fat_per_100g, :fiber_per_100g,
                :has_micronutrients, :nutrients_json, :servings_json, :source_url
            )
            """,
            items,
        )

        conn.execute("INSERT INTO ref_foods_fts(ref_foods_fts) VALUES('rebuild');")

        counts: Dict[str, int] = {}
        diet_counts: Dict[str, int] = {}
        for it in items:
            counts[it["source_db"]] = counts.get(it["source_db"], 0) + 1
            diet_counts[it["diet_flag"]] = diet_counts.get(it["diet_flag"], 0) + 1

        meta = [
            ("schema_version", "1"),
            ("total_items", str(len(items))),
            ("source_counts", json.dumps(counts)),
            ("diet_counts", json.dumps(diet_counts)),
            (
                "attributions",
                "Indian Nutrient Databank (INDB / ICMR-NIN IFCT 2017, CC BY 4.0); "
                "Swiss Food Composition Database (FSVO / BLV, naehrwertdaten.ch).",
            ),
        ]
        conn.executemany("INSERT INTO db_metadata (key, value) VALUES (?, ?)", meta)
        conn.commit()
        conn.execute("VACUUM;")
    finally:
        conn.close()


def main() -> int:
    parser = argparse.ArgumentParser(description="Build bundled nutrition_reference.sqlite")
    parser.add_argument("--fetch", action="store_true", help="Download raw files if absent")
    args = parser.parse_args()

    if args.fetch:
        fetch_raw_datasets()

    indb_path = RAW_DIR / "INDB.xlsx"
    swiss_path = RAW_DIR / "swiss_generic_foods.csv"
    if not indb_path.exists() or not swiss_path.exists():
        print("Raw datasets missing in data/raw/. Run with --fetch to download them.", file=sys.stderr)
        return 1

    indb_items = load_indb_items(indb_path)
    swiss_items = load_swiss_fsvo_items(swiss_path)
    curated_items = load_curated_staples()
    all_items = curated_items + indb_items + swiss_items

    build_sqlite(all_items, OUT_DB)

    size_kb = OUT_DB.stat().st_size / 1024.0
    print(
        f"Built {OUT_DB.relative_to(REPO_ROOT)} ({size_kb:.1f} KB): "
        f"{len(indb_items)} INDB + {len(swiss_items)} Swiss FSVO + {len(curated_items)} curated "
        f"= {len(all_items)} total foods."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
