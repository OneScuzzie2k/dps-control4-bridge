"""Command routing contracts, independent of an installed HA runtime."""
import ast
import asyncio
from pathlib import Path
from types import SimpleNamespace

import pytest


def router():
    source = Path(__file__).parents[1] / 'custom_components/dps_control4/control.py'
    tree = ast.parse(source.read_text())
    tree.body = [node for node in tree.body if isinstance(node, (ast.Assign, ast.ClassDef, ast.AsyncFunctionDef))]
    features = SimpleNamespace(PLAY=1, PAUSE=2, STOP=4, NEXT_TRACK=8, PREVIOUS_TRACK=16)
    namespace = {'MediaPlayerEntityFeature': features}
    exec(compile(tree, str(source), 'exec'), namespace)
    return namespace


def coordinator(adapter, commands=(), playing=False):
    calls = []

    async def service(domain, action, data, **kwargs):
        calls.append((domain, action, data))

    async def bridge(room, command):
        calls.append(('bridge', room, command))

    mapping = {'resolved_adapter': adapter, 'remote': 'remote.tv', 'media_player': 'media_player.tv'}
    states = {'remote.tv': SimpleNamespace(state='on'),
              'media_player.tv': SimpleNamespace(state='playing' if playing else 'paused')}
    return SimpleNamespace(active_source_mapping=lambda room: mapping,
                           room_state=lambda room: {'supported_remote_commands': commands},
                           client=SimpleNamespace(command=bridge),
                           hass=SimpleNamespace(states=SimpleNamespace(get=states.get),
                                                services=SimpleNamespace(async_call=service))), calls


def test_sky_guide_and_numbers_use_only_control4():
    module = router()
    current, calls = coordinator('control4_native', ['guide', 'digit_1', 'digit_0'])

    async def run():
        for key in ['guide', 'digit_1', 'digit_0', 'digit_1']:
            await module['async_control_room'](current, 'room', key)

    asyncio.run(run())
    assert calls == [('bridge', 'room', key) for key in ['guide', 'digit_1', 'digit_0', 'digit_1']]
    with pytest.raises(module['UnsupportedControlAdapter']):
        asyncio.run(module['async_control_room'](current, 'room', 'unknown_command'))


def test_apple_controls_translate_without_duplicate_dispatch():
    module = router()
    current, calls = coordinator('home_assistant_remote', playing=True)

    async def run():
        for key in ['back', 'home', 'play_pause', 'rewind', 'fast_forward']:
            await module['async_control_room'](current, 'room', key)

    asyncio.run(run())
    assert [call[2]['command'] for call in calls] == [['menu'], ['home'], ['pause'], ['skip_backward'], ['skip_forward']]
    assert all(call[:2] == ('remote', 'send_command') for call in calls)
