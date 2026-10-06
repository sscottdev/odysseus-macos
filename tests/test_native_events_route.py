"""/api/events fan-out (src.event_bus.stream/publish) and the run registry
behind /api/chat/runs, for the native macOS client."""

import asyncio
import json

from src import agent_runs, event_bus


async def _next(agen, timeout=1.0):
    return await asyncio.wait_for(agen.__anext__(), timeout)


async def _subscribed(owner, keepalive=15.0):
    """Start a stream and let it register before anything is published."""
    agen = event_bus.stream(owner, keepalive=keepalive)
    first = asyncio.ensure_future(agen.__anext__())
    await asyncio.sleep(0)
    return agen, first


async def test_events_fan_out_to_every_subscriber_of_the_owner():
    (a1, f1), (a2, f2) = await _subscribed("alice"), await _subscribed("Alice")
    event_bus.publish("alice", {"type": "memory_added"})
    for f in (f1, f2):
        frame = await asyncio.wait_for(f, 1.0)
        assert frame.startswith("data: ") and frame.endswith("\n\n")
        assert json.loads(frame[len("data: "):]) == {"type": "memory_added"}
    for a in (a1, a2):
        await a.aclose()
    assert not event_bus._subscribers  # disconnect unregisters


async def test_events_are_scoped_to_the_owning_user():
    bob, bob_first = await _subscribed("bob", keepalive=0.05)
    solo, solo_first = await _subscribed(None)  # single-user mode sees all
    event_bus.publish("alice", {"type": "session_created"})
    event_bus.publish(None, {"type": "research_completed"})
    assert await asyncio.wait_for(bob_first, 1.0) == ": ping\n\n"
    assert json.loads((await asyncio.wait_for(solo_first, 1.0))[6:])["type"] == "session_created"
    assert json.loads((await _next(solo))[6:])["type"] == "research_completed"
    await bob.aclose()
    await solo.aclose()


async def test_chat_run_start_and_finish_events_and_active_runs():
    gate = asyncio.Event()

    async def gen():
        await gate.wait()
        yield "data: hi\n\n"

    sub, first = await _subscribed("alice")
    run = agent_runs.start("sess-native", gen(), owner="alice")
    started = json.loads((await asyncio.wait_for(first, 1.0))[6:])
    assert started == {"type": "chat_run_started", "session_id": "sess-native", "run_id": run.run_id}
    owners_runs = agent_runs.active_runs()
    assert ("alice", {"session_id": "sess-native", "run_id": run.run_id,
                      "started_at": run.started_at, "status": "running"}) in owners_runs
    gate.set()
    finished = json.loads((await _next(sub))[6:])
    assert finished == {"type": "chat_run_finished", "session_id": "sess-native",
                        "run_id": run.run_id, "status": "done"}
    assert all(r["session_id"] != "sess-native" for _, r in agent_runs.active_runs())
    await sub.aclose()
    agent_runs._RUNS.pop("sess-native", None)


async def test_task_notification_is_published_and_still_drains_for_web_ui():
    from src.task_scheduler import TaskScheduler

    sch = TaskScheduler.__new__(TaskScheduler)  # bypass __init__
    sch._pending_notifications = []
    sub, first = await _subscribed("alice")
    sch.add_notification("Daily brief", "success", "t1", owner="alice", body="done")
    event = json.loads((await asyncio.wait_for(first, 1.0))[6:])
    assert event["type"] == "task_notification" and event["task_id"] == "t1"
    assert "owner" not in event
    # The web UI's poll still gets it once, then the list is empty.
    assert [n["task_id"] for n in sch.pop_notifications(owner="alice")] == ["t1"]
    assert sch.pop_notifications(owner="alice") == []
    await sub.aclose()
