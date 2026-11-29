from pathlib import Path
import subprocess


ROOT = Path(__file__).parents[1]


def test_garage_card_live_like_dom_fixtures() -> None:
    result = subprocess.run(
        ["node", str(ROOT / "tests" / "card_dom_fixture.js")],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    )
    assert "room-off=5 watch sources" in result.stdout
    assert "Apple TV remote=PASS" in result.stdout
    assert "Sky remote=PASS" in result.stdout
    assert "listen=16 sources" in result.stdout
    assert "hidden picker source=PASS" in result.stdout
    assert "hidden active source=PASS" in result.stdout
    assert "responsive Sections grid=PASS" in result.stdout
    assert "mobile-20-updates=PASS" in result.stdout
    assert "root-preserved=PASS" in result.stdout
    assert "tab-preserved=PASS" in result.stdout
    assert "live-fields=PASS" in result.stdout
    assert "multi-room-discovery=PASS" in result.stdout
    assert "room-switch=PASS" in result.stdout
    assert "persistence=PASS" in result.stdout
    assert "fixed-room=PASS" in result.stdout
    assert "room-visibility=PASS" in result.stdout
    assert "hidden-default=PASS" in result.stdout
    assert "zero-room-fallback=PASS" in result.stdout


def test_card_passive_update_safety_contract() -> None:
    card = (ROOT / "frontend" / "dps-control4-room-card.js").read_text(encoding="utf-8")
    assert "Room Card v0.11.0" in card
    assert "relevantStateSignature" in card
    assert "signature===this._relevantStateSignature" in card
    assert "patchNode(currentCard,nextCard)" in card
    assert "this.shadowRoot.addEventListener" in card
    assert "this.shadowRoot.innerHTML=markup" in card  # initial mount only
    assert card.count("this.shadowRoot.innerHTML=markup") == 1
    assert "scrollIntoView" not in card
    assert ".focus(" not in card
    assert "window.scrollTo" not in card
    assert "replaceChildren" not in card
    assert "ResizeObserver" not in card
    assert "MutationObserver" not in card
    assert "dps-control4-room-card:selected-room:" in card
    assert "config_entry_id" in card and "via_device_id" in card
    assert 'this.currentEntity()' in card
    assert "hidden_rooms" in card
    assert 'data-visibility-action="show"' in card
    assert 'data-visibility-action="hide"' in card
    assert 'data-visibility-action="reset"' in card
    assert "No rooms shown" in card
