"""Subset the bar's fonts and print (NAME . CODEPOINT) for each icon.

Usage: guix shell python python-fonttools -- python3 -I build.py \
         MaterialSymbolsRounded.ttf GoogleSansFlex.ttf OUT_DIR
"""
import sys

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

ICONS = """
battery_0_bar battery_1_bar battery_2_bar battery_3_bar battery_4_bar battery_5_bar
battery_6_bar battery_full battery_charging_20 battery_charging_30 battery_charging_50
battery_charging_60 battery_charging_80 battery_charging_90 battery_charging_full
balance energy_savings_leaf rocket_launch
bluetooth bluetooth_connected bluetooth_disabled headphones speaker smartphone mouse keyboard
cable wifi_off wifi_find network_wifi network_wifi_1_bar network_wifi_2_bar network_wifi_3_bar
signal_wifi_0_bar
no_sound volume_up volume_down volume_mute mic mic_off
calendar_month schedule sync sync_problem sync_disabled usb
keyboard_capslock_badge looks_one star forum music_cast checklist monitor_heart
""".split()


def rename(font, family):
    for record in list(font["name"].names):
        if record.nameID in (1, 3, 4, 6, 16, 17, 21, 22, 25):
            font["name"].removeNames(nameID=record.nameID)
    for name_id, value in ((1, family), (2, "Regular"), (3, family), (4, family),
                           (6, family.replace(" ", ""))):
        font["name"].setName(value, name_id, 3, 1, 0x409)


def write(font, family, codepoints, path):
    options = subset.Options()
    options.name_IDs = [0, 1, 2, 3, 4, 6, 13, 14]
    options.layout_features = ["kern"]
    options.notdef_outline = True
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=codepoints)
    subsetter.subset(font)
    rename(font, family)
    font.save(path)


def icon_codepoints(font):
    letters = {glyph: chr(code) for code, glyph in font.getBestCmap().items() if code < 128}
    codes = {glyph: code for code, glyph in font.getBestCmap().items() if code >= 0xE000}
    found = {}
    for lookup in font["GSUB"].table.LookupList.Lookup:
        for table in lookup.SubTable:
            table = getattr(table, "ExtSubTable", table)
            for first, ligatures in getattr(table, "ligatures", {}).items():
                for ligature in ligatures:
                    parts = [first, *ligature.Component]
                    if ligature.LigGlyph in codes and all(part in letters for part in parts):
                        found["".join(letters[part] for part in parts)] = codes[ligature.LigGlyph]
    return {name: found[name] for name in ICONS}


symbols, sans, out = sys.argv[1:4]
icons = icon_codepoints(TTFont(symbols))
for fill, family in ((0, "Burl Icons"), (1, "Burl Icons Filled")):
    font = instantiateVariableFont(
        TTFont(symbols), {"FILL": fill, "GRAD": -25, "opsz": 20, "wght": 400})
    write(font, family, icons.values(), f"{out}/{family.replace(' ', '')}.ttf")
font = instantiateVariableFont(
    TTFont(sans), {"opsz": 14, "wdth": 100, "wght": 400, "GRAD": 0, "ROND": 25, "slnt": 0})
write(font, "Burl Sans", range(0x20, 0x250), f"{out}/BurlSans.ttf")
for name, code in sorted(icons.items()):
    print(f'    ("{name}" . #x{code:x})')
