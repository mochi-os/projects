# Mochi Projects app
# Copyright © 2026 Mochisoft OÜ
# SPDX-License-Identifier: AGPL-3.0-only
# This file is part of Mochi, licensed under the GNU AGPL v3 with the
# Mochi Application Interface Exception - see license.txt and license-exception.md.

# The most characters a class, field, option or view id holds.
STRUCTURAL_LENGTH = 100

# structural_character(character) -> whether one character may stand in a
# structural id: a letter or a mark of any script, a decimal digit, "_" or "-".
# The web client's isStructuralId holds the same rule.
def structural_character(character):
	if character.isalnum() or character == "_" or character == "-":
		return True
	return mochi.text.valid(character, "^\\p{M}$")

# structural_id(name) -> string: the readable id a class, field, option or view
# takes from its name: the name lower-cased, its structural characters kept and
# each run of others one "_", with no "_" at either end, at most
# STRUCTURAL_LENGTH characters. "" when nothing usable survives. An id is a
# key, a URL segment and an element of a comma-separated list. Walked by
# character, not byte: a byte of a letter outside ASCII is no letter.
def structural_id(name):
	out = []
	for character in name.strip().lower().codepoints():
		if not structural_character(character):
			character = "_"
		if character == "_" and out and out[-1] == "_":
			continue
		out.append(character)
	value = "".join(out).strip("_")
	return "".join(list(value.codepoints())[:STRUCTURAL_LENGTH]).strip("_")

# structural_valid(value) -> whether value may stand as a structural id: one to
# STRUCTURAL_LENGTH structural characters, lower-cased. A renamed field's id and
# an imported design's ids meet it.
def structural_valid(value):
	if type(value) != "string" or not value or value != value.lower():
		return False
	characters = list(value.codepoints())
	if len(characters) > STRUCTURAL_LENGTH:
		return False
	for character in characters:
		if not structural_character(character):
			return False
	return True

# structural_unique(base, taken) -> base, or base with the first numeric suffix
# ("_2", "_3" and on) taken(id) answers False for: two names that fold to one
# id each get their own. "" if none is free.
def structural_unique(base, taken):
	if not taken(base):
		return base
	characters = list(base.codepoints())
	for number in range(2, 10000):
		suffix = "_" + str(number)
		candidate = "".join(characters[:STRUCTURAL_LENGTH - len(suffix)]) + suffix
		if not taken(candidate):
			return candidate
	return ""

# name_held(rows, name) -> whether one of rows (each with a "name") is called
# name, ignoring case and the spaces around it: a second class, field, option
# or view of one name is refused, where two names that only fold to one id are
# both kept (structural_unique).
def name_held(rows, name):
	wanted = name.strip().lower()
	for row in rows or []:
		if (row["name"] or "").strip().lower() == wanted:
			return True
	return False

# decimal(value) -> bool: whether value is a non-empty ASCII decimal string.
# Unlike .isdigit(), rejects Unicode digit forms that int() would abort on.
def decimal(value):
    if not value:
        return False
    for c in value.elems():
        if c not in "0123456789":
            return False
    return True

def remote_dict(response):
	"""A remote response is usable only if it is a dict. mochi.remote.request
	returns whatever the far end encoded, so a hostile or buggy peer answering
	with a list or a string gives a value with no .get - and subscripting it
	aborts the handler part-done. Callers keep their existing falsy tests."""
	return response if type(response) == "dict" else None

# access_ask asks the owner of a subscribed project what this user may do
# there, and keeps the answer in projects.access. Answers (level, response):
# the level, "" when the owner allows nothing, or None when there is no answer,
# with response saying why (remote_error).
def access_ask(project_id, row):
	server = row["server"] or ""
	peer = mochi.remote.peer(server) if server else None
	# The owner checks the authenticated sender, which remote.request
	# stamps with this user's identity - no payload needed.
	response = remote_dict(mochi.remote.request(project_id, "projects", "access/check", {}, peer))
	if not response or response.get("transport") or response.get("error"):
		return None, response
	access = ""
	for level in ["design", "write", "comment", "view"]:
		if response.get(level):
			access = level
			break
	mochi.db.execute("update projects set access=?, checked=? where id=?", access, mochi.time.now(), project_id)
	return access, response

# access_interval: how often a view of a subscribed project asks its owner again
# for this user's level, in seconds.
access_interval = 60

# schedule_access asks the owner again after -/information has answered with
# the level it last confirmed, and tells an open page when the level moved.
def schedule_access(e):
	if e.source != "schedule":
		return
	project_id = e.data.get("project", "")
	if not mochi.text.valid(project_id, "entity"):
		return
	row = mochi.db.row("select access, server from projects where id=? and owner=0", project_id)
	if not row:
		return
	access, _ = access_ask(project_id, row)
	if access == None or access == row["access"]:
		return
	fingerprint = mochi.entity.fingerprint(project_id)
	if fingerprint:
		mochi.websocket.write(fingerprint, {"type": "project/update", "project": project_id})

# The statuses a far end's refusal may be answered with here. Any other is
# answered as 502: to every client of this server 401 means the caller's own
# session has ended and 407 the proxy's, and a peer's answer says nothing about
# either, nor may it pass as a success.
REMOTE_STATUSES = (400, 403, 404, 409, 502)

# remote_answer(response, code=502) -> (status, key, args): what a far end's
# refusal is answered with here, from a fixed set: its status where
# REMOTE_STATUSES holds it, else 502; code where it names none (502 where code
# is not in the set); its label key
# only where it names one of this app's errors, else errors.remote, so a peer's
# own text never reaches a toast; and its arguments only where they are a dict
# of strings and numbers, anything else in it dropped, since one of another
# shape would end the action in a.error.label.
def remote_answer(response, code=502):
	response = response if type(response) == "dict" else {}
	status = response.get("code")
	if type(status) == "float":
		status = int(status)
	if status == None:
		status = code if code in REMOTE_STATUSES else 502
	elif type(status) != "int" or status not in REMOTE_STATUSES:
		status = 502
	key = response.get("error")
	if type(key) != "string" or not key.startswith("errors.") or mochi.app.label(key) == key:
		key = "errors.remote"
	args = {}
	given = response.get("args")
	if type(given) == "dict":
		for name, value in given.items():
			if type(name) == "string" and type(value) in ("string", "int", "float"):
				args[name] = value
	return status, key, args

# remote_status(response, code=502) -> the status a far end's refusal is
# answered with here (remote_answer).
def remote_status(response, code=502):
	return remote_answer(response, code)[0]

# remote_refusal(response, code=502) -> {"error", "code", "args"}: a failed
# mochi.remote.request as this app refuses it. A core-authored transport failure
# (marked "transport") is the generic errors.remote, its detail kept in the
# server log, and so is no answer at all: remote_dict gives None for a far end
# answering in the wrong shape. A far-end app's answer is mapped by
# remote_answer.
def remote_refusal(response, code=502):
	if not response:
		return {"error": "errors.remote", "code": code, "args": {}}
	if response.get("transport"):
		mochi.log.info("Remote transport error: %s", response.get("error", ""))
		return {"error": "errors.remote", "code": remote_status(response, code), "args": {}}
	status, key, args = remote_answer(response, code)
	return {"error": key, "code": status, "args": args}

# remote_error(a, response, code=502): answer the action with a failed
# mochi.remote.request (remote_refusal).
def remote_error(a, response, code=502):
	respond(a, remote_refusal(response, code))

# notify(topic, object, title, body, url, event_id, name) raises a notification
# for this user about object, the item it concerns: opening the item clears it
# (action_object_get) and purging its project deletes it (notifications_forget),
# each by that key. name, the project's name, is what the notification
# settings call the topic.
def notify(topic, object="", title="", body="", url="", event_id="", name=""):
	mochi.service.call("notifications", "send", topic, object, title, body, url, mochi.app.label("notifications.topic." + topic.replace("/", ".")), name, "", None, event_id)

# notifications_forget(ids): delete the notifications this user holds about
# each item of ids, which is gone, and the topic rows their sends made, which
# name it in the notification settings. Only an item a topic row names was ever
# notified, so one listing of this app's topics finds them rather than a call
# per item of a large project.
def notifications_forget(ids):
	wanted = {id: True for id in ids if id}
	if not wanted:
		return
	rows = [row for row in (mochi.service.call("notifications", "topics") or []) if type(row) == "dict" and row.get("object") in wanted]
	deleted = {}
	for row in rows:
		mochi.service.call("notifications", "topic/remove", row.get("topic", ""), row.get("object", ""))
		if row.get("object") not in deleted:
			deleted[row.get("object")] = True
			mochi.service.call("notifications", "delete/object", row.get("object", ""))

# object_url(project_id, object_id="") -> the address of an item of a project,
# of the project where no item is named, or of the app where the project has no
# fingerprint. The path the app is served on is its manifest's and the user's
# (mochi.app.url), not a literal. An item is named only by an id in the shape
# mochi.uid() mints, so no caller can hand the address a path of its own.
def object_url(project_id, object_id=""):
	prefix = "/" + mochi.app.url()
	fp = mochi.entity.fingerprint(project_id)
	if not fp:
		return prefix
	return prefix + "/" + fp + ("/" + object_id if identifier(object_id) else "")

# Helper to create P2P message headers
def p2p_headers(from_id, to_id, event):
	return {
		"from": from_id,
		"to": to_id,
		"service": "projects",
		"event": event
	}

# Send a subscribe/unsubscribe to an owner whose entity may not resolve (private
# entities never list, public entries expire offline). A stored "p2p/<peer>"
# server pins the queue row to that peer so the send parks until it reconnects;
# hostname servers still route via the directory.
def registration_send(server, headers, content):
	peer = server[len("p2p/"):] if server and server.startswith("p2p/") else ""
	if peer:
		mochi.message.send.peer(peer, headers, content)
	else:
		mochi.message.send(headers, content)

# SQLite binds one variable per "?" and the ncruces driver caps them at 32766,
# so an "object in (?,?,...)" built from a whole project's object list fails
# outright once the project is large enough. Chunk instead. Every row for one
# object lands in the same chunk, so per-object ordering survives.
IN_CHUNK = 500

def rows_in(before, ids, after=""):
	"""Run a "... in (?,...)" query over ids in chunks and concatenate."""
	out = []
	for start in range(0, len(ids), IN_CHUNK):
		chunk = ids[start:start + IN_CHUNK]
		placeholders = ",".join(["?" for _ in chunk])
		out.extend(mochi.db.rows(before + placeholders + after, *chunk) or [])
	return out

# broadcast_event(project_id, event, data, exclude=None, handle=None) sends an
# event to a project's subscribers through core's durable broadcast log, each
# one rechecked for view access (recipients), so a revocation cuts the flow
# even when the subscriber row is stale. Answers whether a subscriber failed
# the view check, which brings the full revalidation. Within a transaction (handle) the
# subscribers are read through it, and dropping one that failed is left to the
# caller once it commits (events_commit), since that writes and sends. There
# the event goes out when the transaction commits, so a change rolled back
# after a refusal sends none of its events.
def broadcast_event(project_id, event, data, exclude=None, handle=None):
	if not project_id:
		return False
	suspended = broadcast_faults(event, data)
	if suspended == None:
		return False
	allowed, stale = recipients(project_id, handle)
	ids = [s["id"] for s in allowed if s["id"] not in suspended]
	if handle:
		handle.broadcast(project_id, project_id, ids, "projects", event, data, exclude or "")
	else:
		mochi.broadcast.send(project_id, project_id, ids, "projects", event, data, exclude or "")
	return stale

# broadcast_faults(event, data) -> the recipients the broadcast finds
# suspended, which it does not send to, or None when it is lost: the fault
# points of a broadcast. "fail/broadcast" names the broadcasts the owner never
# sends, as when they are lost, comma-separated, each "<event>" or
# "<event>:<text>", the second for one whose data holds text; "hold/broadcast"
# ("<seconds>:<event>" or "<seconds>:<event>:<text>") holds one back before it
# goes; "fail/unreachable" names the recipients (comma-separated) the broadcast
# finds suspended, each dropped as error_subscriber_unreachable drops one.
def broadcast_faults(event, data):
	held = development("hold/broadcast", "").split(":", 2)
	if len(held) >= 2 and held[1] == event and (len(held) < 3 or held[2] in json.encode(data)) and mochi.text.valid(held[0], "natural"):
		development_wait(int(held[0]))
	for lost in development_list("fail/broadcast"):
		named = lost.split(":", 1)
		if named[0] == event and (len(named) < 2 or named[1] in json.encode(data)):
			return None
	suspended = [entity for entity in development_list("fail/unreachable") if mochi.text.valid(entity, "entity")]
	for entity in suspended:
		mochi.schedule.after("schedule_drop", {"entity": entity}, 0)
	return suspended

# recipients(project_id, handle=None) -> (rows, stale): the members of a project
# this user owns that a fan-out may reach, each {id, name}: the subscribers that
# still pass the view check, without the owner's own identity, which a message
# sent to it would deliver back here. stale says a row failed the check: access
# comes via groups and wildcards, so a revocation the app never saw leaves a
# row. Outside a transaction the rows that failed are dropped at once
# (subscribers_revalidate); within one (handle), where the rows are read, that
# is left to the caller once it commits (events_commit). A replica holds its
# owner's roster in the same table and answers none: only the owner sends.
def recipients(project_id, handle=None):
	database = handle or mochi.db
	if not database.exists("select 1 from projects where id=? and owner=1", project_id):
		return [], False
	owner = get_owner_identity(project_id, handle)
	allowed = []
	stale = False
	for s in database.rows("select id, name from subscribers where project=?", project_id) or []:
		if s["id"] == owner:
			continue
		if check_project_access(s["id"], project_id, "view"):
			allowed.append(s)
		else:
			stale = True
	if stale and not handle:
		subscribers_revalidate(project_id)
	return allowed, stale

# Drop every subscriber that no longer passes the view check (access comes via
# groups and wildcards, so a revoked subject does not map to rows) and send each
# an access/revoke so its server purges the replica. The owner's own row is
# always kept. Every row goes before the remaining members are told, so the
# member/remove broadcasts find no row left to fail the check.
def subscribers_revalidate(project_id):
	if not mochi.db.exists("select 1 from projects where id=? and owner=1", project_id):
		return
	owner = get_owner_identity(project_id)
	removed = []
	for s in mochi.db.rows("select id from subscribers where project=?", project_id) or []:
		if s["id"] == owner or check_project_access(s["id"], project_id, "view"):
			continue
		mochi.message.send(p2p_headers(project_id, s["id"], "access/revoke"), {})
		subscriber_remove(project_id, s["id"])
		removed.append(s["id"])
	if removed:
		for member in removed:
			roster_change(project_id, member)
		row_set("projects", "id=?", [project_id], {"updated": mochi.time.now()})
		fingerprint = mochi.entity.fingerprint(project_id)
		if fingerprint:
			mochi.websocket.write(fingerprint, {"type": "project/update", "project": project_id})

# subscriber_remove(project_id, member): a member leaves a project this user owns -
# their watcher rows, their subscriber row and core's record of them for
# replay. Dropping them from the fan-out list stops new events but not replay:
# core keeps a subscription record so a lagging subscriber can resync, on the
# log's own clock, so without it a member who left, or whose access was
# withdrawn, could still pull the events made after. Their activity stays: it
# is the project's history, which replicas and exports keep too. Telling the
# remaining members (member/remove) is the caller's, once every row has gone.
def subscriber_remove(project_id, member):
	row_remove("watchers", "user=? and object in (select id from objects where project=?)", [member, project_id])
	row_remove("subscribers", "project=? and id=?", [project_id, member])
	mochi.broadcast.subscriber.remove(project_id, member)

def subscriber_drop(entity):
	"""Drop a subscriber from every project this user owns that has one, except
	where that row is the project owner's own, which subscribers_revalidate
	keeps too. A replica's rows are its owner's roster, never dropped here."""
	for row in mochi.db.rows("select s.project as project from subscribers s join projects p on p.id=s.project where s.id=? and p.owner=1", entity) or []:
		if get_owner_identity(row["project"]) == entity:
			continue
		subscriber_remove(row["project"], entity)
		roster_change(row["project"], entity)

# The seconds a project's members wait, after one roster broadcast, before the
# next (roster_change); and the most members one names, the rest left for the
# next. Each broadcast is one send to every member, so a member leaving and
# joining over and over, or identities minted to subscribe once each, cost the
# owner one fan-out a window however many there are.
ROSTER_WAIT = 60
ROSTER_LIMIT = 500

# roster_change(project_id, member): member joined, was renamed in or left the
# roster of a project this user owns. The other members hear of it in one
# member/roster broadcast (roster_send): at once where none went within the
# last ROSTER_WAIT seconds, else when that window ends, together with every
# change made meanwhile. Members also take the whole roster on every schema
# pull and sync batch.
def roster_change(project_id, member):
	mochi.db.execute("insert or ignore into roster ( project, id ) values ( ?, ? )", project_id, member)
	if not schema_pending(project_id, "schedule_roster"):
		roster_send(project_id)

# roster_send(project_id): tell a project's members of the roster changes held
# for it, each member named once as the roster now stands (added with their
# name, or removed), and hold the next broadcast back for ROSTER_WAIT seconds.
def roster_send(project_id):
	if not mochi.db.exists("select 1 from projects where id=? and owner=1", project_id):
		mochi.db.execute("delete from roster where project=?", project_id)
		return
	members = [row["id"] for row in mochi.db.rows("select id from roster where project=? limit ?", project_id, ROSTER_LIMIT) or []]
	if not members:
		return
	marks = ", ".join(["?"] * len(members))
	mochi.db.execute("delete from roster where project=? and id in (" + marks + ")", [project_id] + members)
	names = {row["id"]: row["name"] for row in mochi.db.rows("select id, name from subscribers where project=? and id in (" + marks + ")", [project_id] + members) or []}
	added = [{"id": member, "name": names[member]} for member in members if member in names]
	removed = [member for member in members if member not in names]
	broadcast_event(project_id, "member/roster", {"project": project_id, "added": added, "removed": removed})
	mochi.schedule.after("schedule_roster", {"project": project_id}, development("roster/wait", ROSTER_WAIT))

# schedule_roster(e): the end of a roster broadcast's window, which sends the
# changes held meanwhile, if any, and opens another window after them.
def schedule_roster(e):
	if e.source != "schedule":
		return
	project_id = e.data.get("project", "")
	if not mochi.text.valid(project_id, "entity"):
		return
	roster_send(project_id)

# error_message_timeout: core calls this when a fan-out to a subscriber aged
# out undelivered. Remove them only when the directory shows no host left
# (locations == 0) - definitely gone, not a transient outage or a server
# migration in progress.
def error_message_timeout(e):
	if e.detail.get("locations", 1) != 0:
		return
	subscriber_drop(e.entity)

# error_subscriber_unreachable: core suspended this subscriber - every
# delivery across the whole evict window failed with no contradicting
# success - and asks us to drop them so fan-out stops paying for a dead
# host. If they return, they re-subscribe. Core asks from inside the broadcast
# that found them suspended, which a change sends before its transaction
# commits (events_commit), so the drop, which writes, is left to a scheduled
# task: written here, it would wait on the lock that transaction holds until it
# timed out.
def error_subscriber_unreachable(e):
	mochi.schedule.after("schedule_drop", {"entity": e.entity}, 0)

# schedule_drop(e): the drop error_subscriber_unreachable put off.
def schedule_drop(e):
	if e.source != "schedule":
		return
	entity = e.data.get("entity", "")
	if not mochi.text.valid(entity, "entity"):
		return
	subscriber_drop(entity)

# error_broadcast_gap: core calls this when an unfillable broadcast gap was
# skipped and events were permanently lost. broadcast/resync can't replay a
# pruned gap, so pull a fresh full snapshot.
def error_broadcast_gap(e):
	request_resync(e.entity)

# idle_resync_age: how long without applying any broadcast from a subscribed
# project before the next view re-subscribes (the owner may have pruned us
# after a long idle). Matches core's broadcast_log_age.
idle_resync_age = 7 * 86400

# The seconds after a pull before request_resync starts another.
RESYNC_THROTTLE = 60

# request_resync pulls a fresh schema dump from the owner when an incoming event
# references data we lack (out-of-order or lost delivery). Throttled to once a
# minute (RESYNC_THROTTLE).
def request_resync(project_id, repeat=False, budget=None, force=False):
	"""Returns True iff a fresh schema was actually fetched and applied.
	Returns False when we're not a subscriber, the throttle window blocks
	the call, or the remote request fails — so callers don't lie about
	convergence. repeat marks the fresh pull a pull that skipped late rows
	asked for (schedule_resync). budget is the seconds the call may spend on
	parts after the first, SCHEMA_TIME when None (it is defined after this).
	force, for a resync the user asks for, starts it at once whatever is under
	way."""
	row = mochi.db.row("select server, synced from projects where id=? and owner=0", project_id)
	if not row:
		return False
	now = mochi.time.now()
	# A pull under way, its continuation pending, finishes first: one started
	# beside it would replace it and take the project again from the start,
	# and with steady events nothing would ever be pruned. One within the last
	# minute stands. What asked for this one - a gap, an event naming what is
	# not held - may need what they read before it, so it runs after them
	# rather than not at all.
	pending = schema_continuing(project_id)
	throttle = development("resync/throttle", RESYNC_THROTTLE)
	if not force and (pending or (row["synced"] and now - row["synced"] < throttle)):
		resync_defer(project_id, repeat, throttle + 1 if pending else throttle + 1 - (now - row["synced"]))
		return False
	# Stamp the throttle window even before the request completes — a
	# slow owner shouldn't let concurrent events queue up duplicate
	# resync calls.
	row_set("projects", "id=?", [project_id], {"synced": now})
	server = row["server"] or ""
	peer = ""
	if server:
		peer = mochi.remote.peer(server)
	# What the replica holds before the first part is read: only those rows may
	# be pruned once the pull completes. The pull's own rows go in first, so a
	# live event landing after the read cancels its prune (schema_cancel).
	pull = schema_begin(project_id, True, repeat)
	held = schema_holdings(project_id)
	# Fault point "hold/stock": the seconds the pull waits once it has taken
	# stock, so a flow lands rows it did not hold before its first part.
	development_hold("hold/stock")
	schema = schema_fetch(project_id, peer, SCHEMA_START)
	if not schema or schema.get("error"):
		schema_end(project_id, pull)
		return False
	schema_claim(project_id, pull)
	if not insert_schema(project_id, schema, peer, now, held, 0, budget, pull):
		return False
	schema_completed(project_id)
	return True

# schema_continuing(project_id) -> bool: whether a continuation of the project's own
# pull is pending. One of a pull replaced since, or of a subscription dropped,
# does nothing when it comes due, and holds no resync off.
def schema_continuing(project_id):
	for scheduled in mochi.schedule.list():
		if scheduled.event == "schedule_schema" and scheduled.data.get("project") == project_id and schema_current(project_id, schema_pull(scheduled.data.get("pull"))):
			return True
	return False

# schema_pending(project_id, event) -> bool: whether a scheduled event of the
# project is pending.
def schema_pending(project_id, event):
	for scheduled in mochi.schedule.list():
		if scheduled.event == event and scheduled.data.get("project") == project_id:
			return True
	return False

# resync_defer(project_id, repeat, wait) puts off a resync request_resync could not
# start for wait seconds, once a project however often it is asked for
# meanwhile.
def resync_defer(project_id, repeat, wait):
	if not schema_pending(project_id, "schedule_resync"):
		mochi.schedule.after("schedule_resync", {"project": project_id, "repeat": repeat}, wait)

# schedule_resync(e): the fresh pull a pull that skipped late rows asked for,
# once request_resync's throttle has passed, which asks for none after it; or a
# resync put off (resync_defer), put off again while a pull still runs.
def schedule_resync(e):
	if e.source != "schedule":
		return
	project_id = e.data.get("project", "")
	if not mochi.text.valid(project_id, "entity"):
		return
	request_resync(project_id, e.data.get("repeat", True) != False)

# Re-subscribe an idle project (idle_resync_age) with its owner; event_subscribe
# is idempotent and pushes catch-up to a member it has not sent the project to
# within snapshot_seconds, far less than the idle age. touch() stamps the timer
# so this fires once per window.
def maybe_resubscribe(a, project_id):
	user_id = a.user.identity.id if a.user else None
	if not user_id:
		return
	row = mochi.db.row("select server from projects where id=? and owner=0", project_id)
	if not row:
		return
	if mochi.time.now() - mochi.broadcast.seen(project_id) <= idle_resync_age:
		return
	registration_send(row["server"], p2p_headers(user_id, project_id, "subscribe"), {"name": a.user.identity.name})
	mochi.broadcast.touch(project_id)

# --- Fractional-index rank keys (#53) ---------------------------------------
# Evan Wallace's fractional indexing: a key is a length-prefixed integer header
# plus a fraction, over an ASCII-sorted base-62 alphabet so SQLite BINARY order
# matches. Append and prepend step the header. Only the owner mints keys, in a
# mochi.db.transaction, which core begins holding the database's write lock: two
# moves, or a move and a create, that read one gap at once would each mint the
# key in it. Every read and write of the mint goes through that transaction,
# since a statement outside it would wait on the lock it holds. A move names
# the object it was dropped beside and takes a key in the gap next to that
# object's across the whole project, so no other object holds it; every object
# that shares the neighbour's key is first given one of its own. The keys a
# move writes go to subscribers in one object/ranks event, applied as sent.
RANK_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
RANK_HEADERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
RANK_SMALLEST = "A00000000000000000000000000"  # 'A' + 26 zeros: smallest integer header
RANK_LENGTH = 1024  # the longest key a copy takes from its owner
# A move that writes a key longer than RANK_SPREAD spreads its neighbours' keys
# again (rank_respread); one object/ranks event carries at most RANK_CHUNK keys.
RANK_SPREAD = 96
RANK_CHUNK = 200

def rank_int_length(head):
	i = RANK_HEADERS.index(head)
	return (i - 26) + 2 if i >= 26 else (25 - i) + 2

def rank_int_part(key):
	return key[:rank_int_length(key[0])]

def rank_increment(x):
	# Next integer after header+digits x, or None on overflow.
	head = x[0]
	digits = [x[i] for i in range(1, len(x))]
	carry = True
	for i in range(len(digits) - 1, -1, -1):
		if not carry:
			break
		d = RANK_ALPHABET.index(digits[i]) + 1
		if d == 62:
			digits[i] = RANK_ALPHABET[0]
		else:
			digits[i] = RANK_ALPHABET[d]
			carry = False
	if not carry:
		return head + "".join(digits)
	if head == "Z":
		return "a" + RANK_ALPHABET[0]
	if head == "z":
		return None
	h = RANK_HEADERS[RANK_HEADERS.index(head) + 1]
	if RANK_HEADERS.index(h) >= 26:
		digits.append(RANK_ALPHABET[0])
	else:
		digits.pop()
	return h + "".join(digits)

def rank_decrement(x):
	# Previous integer before header+digits x, or None on underflow.
	head = x[0]
	digits = [x[i] for i in range(1, len(x))]
	borrow = True
	for i in range(len(digits) - 1, -1, -1):
		if not borrow:
			break
		d = RANK_ALPHABET.index(digits[i]) - 1
		if d == -1:
			digits[i] = RANK_ALPHABET[61]
		else:
			digits[i] = RANK_ALPHABET[d]
			borrow = False
	if not borrow:
		return head + "".join(digits)
	if head == "a":
		return "Z" + RANK_ALPHABET[61]
	if head == "A":
		return None
	h = RANK_HEADERS[RANK_HEADERS.index(head) - 1]
	if RANK_HEADERS.index(h) < 26:
		digits.append(RANK_ALPHABET[61])
	else:
		digits.pop()
	return h + "".join(digits)

def rank_midpoint(a, b):
	# A fractional string strictly between a and b (b None = open upper bound).
	zero = RANK_ALPHABET[0]
	if b != None and len(b) > 0:
		n = 0
		for _ in range(4096):
			ca = a[n] if n < len(a) else zero
			if ca != b[n]:
				break
			n += 1
			if n >= len(b):
				break
		if n > 0:
			return b[:n] + rank_midpoint(a[n:], b[n:])
	da = RANK_ALPHABET.index(a[0]) if len(a) > 0 else 0
	db = RANK_ALPHABET.index(b[0]) if (b != None and len(b) > 0) else 62
	if db - da > 1:
		return RANK_ALPHABET[(da + db) // 2]
	if b != None and len(b) > 1:
		return b[:1]
	return RANK_ALPHABET[da] + rank_midpoint(a[1:] if len(a) > 0 else "", None)

def rank_canonical(key):
	# True if key is a valid canonical fractional-index key, vs an integer rank
	# from before keys were canonical (sent by an owner as a number, or stored
	# by a copy as digits, rank_copy). Kept for good: a copy stores an unusable
	# key an owner sends as an integer, so a key read back is never assumed
	# canonical. The keys a server held before keys were canonical were rewritten
	# by rank_rebuild.
	if key == None or type(key) != "string" or len(key) == 0:
		return False
	if RANK_HEADERS.find(key[0]) < 0:
		return False
	return rank_int_length(key[0]) <= len(key)

def rank_between(a, b):
	# A key strictly between a and b (None = before-all / after-all). An integer
	# rank cannot be placed on the canonical scale, so it is treated as an open
	# boundary (rank_canonical).
	# Development value "ranks/work": the rounds of work each key takes to
	# mint, so moves and creates made at once overlap.
	for _ in range(development("ranks/work", 0)):
		pass
	if not rank_canonical(a):
		a = None
	if not rank_canonical(b):
		b = None
	if a == None and b == None:
		return "a" + RANK_ALPHABET[0]
	if a == None:
		ib = rank_int_part(b)
		fb = b[len(ib):]
		if ib == RANK_SMALLEST:
			return ib + rank_midpoint("", fb)
		if ib < b:
			return ib
		return rank_decrement(ib)
	if b == None:
		ia = rank_int_part(a)
		fa = a[len(ia):]
		i = rank_increment(ia)
		return (ia + rank_midpoint(fa, None)) if i == None else i
	ia = rank_int_part(a)
	fa = a[len(ia):]
	ib = rank_int_part(b)
	fb = b[len(ib):]
	if ia == ib:
		return ia + rank_midpoint(fa, fb)
	i = rank_increment(ia)
	if i != None and i < b:
		return i
	return ia + rank_midpoint(fa, None)

# rank_spread(a, b, n) -> n keys strictly between a and b (None = open), in
# order. Between two keys they are bisected, the middle one first and each half
# the same way, so their length grows with the log of n, not with n; toward an
# open end each steps on from the last, as an append does. Wallace's
# generateNKeysBetween, mirrored by rankSpread in lib/web.
def rank_spread(a, b, n):
	if n <= 0:
		return []
	if n == 1:
		return [rank_between(a, b)]
	if b == None:
		keys = [rank_between(a, None)]
		for _ in range(n - 1):
			keys.append(rank_between(keys[-1], None))
		return keys
	if a == None:
		keys = [rank_between(None, b)]
		for _ in range(n - 1):
			keys.append(rank_between(None, keys[-1]))
		return list(reversed(keys))
	middle = n // 2
	key = rank_between(a, b)
	return rank_spread(a, key, middle) + [key] + rank_spread(key, b, n - middle - 1)

# rank_valid(key) -> whether key is one a copy takes from its owner: canonical,
# over the alphabet and no longer than RANK_LENGTH.
def rank_valid(key):
	return rank_canonical(key) and len(key) <= RANK_LENGTH and key.lstrip(RANK_ALPHABET) == ""

# rank_copy(value) -> the key a copy stores for an object its owner sends whole
# (a create, its answer, a sync): a valid key as it is, and anything else as an
# integer from before keys were canonical, 0 when it is not one. The column is
# text, so the integer is written as twenty digits, offset to be positive: such
# keys then order as their numbers do, and before every canonical key, whose
# first character is a letter.
def rank_copy(value):
	if rank_valid(value):
		return value
	number = max(-RANK_OFFSET, min(RANK_OFFSET - 1, safe_int(value))) + RANK_OFFSET
	digits = str(number)
	return "0" * (20 - len(digits)) + digits

# The offset rank_copy adds to an integer key: half of twenty digits' range.
RANK_OFFSET = 10000000000000000000

# rank_rebuild() makes objects.rank the text column its keys are, for a database
# made when it was declared an integer, and gives every object a key that is
# not a valid one (rank_valid) - an integer from before keys were canonical,
# or anything else - a canonical key in the place it holds in its project's
# order: between the valid keys either side of it (rank_spread). SQLite orders
# integers before text, so the integers come first, as they did. Objects are
# referenced by foreign keys, so the table is not rebuilt: the column is
# renamed, a text one added and filled, and the old one dropped, its index
# with it.
def rank_rebuild():
	mochi.db.execute("alter table objects rename column rank to legacy")
	mochi.db.execute("alter table objects add column rank text not null default ''")
	mochi.db.execute("update objects set rank=legacy")
	for project in mochi.db.rows("select distinct project from objects") or []:
		rows = mochi.db.rows("select id, legacy from objects where project=? order by legacy asc, created desc, id desc", project["project"]) or []
		run = []
		previous = None
		for row in list(rows) + [None]:
			key = row["legacy"] if row else None
			if row and not rank_valid(key):
				run.append(row["id"])
				continue
			if run:
				for object_id, fresh in zip(run, rank_spread(previous, key, len(run))):
					mochi.db.execute("update objects set rank=? where id=?", fresh, object_id)
				run = []
			previous = key
	mochi.db.execute("drop index if exists objects_rank")
	mochi.db.execute("alter table objects drop column legacy")
	mochi.db.execute("create index if not exists objects_rank on objects(project, rank)")

# version_take(versions, object_id, handle) -> the version object_id takes in the
# change whose transaction handle is. An owner counts in an object's version
# every change it makes to the object - its values, parent, class and key, a key
# it unties or spreads again included - raised once in the change's own
# transaction, and every event and answer that writes the object carries it, so
# a copy orders two changes made in one second, and keeps a later key over an
# earlier answer's. versions holds what the change has taken, {id: version}, so
# each object it changes is raised once however many of its rows it writes.
def version_take(versions, object_id, handle):
	if object_id not in versions:
		handle.execute("update objects set version=version+1 where id=?", object_id)
		row = handle.row("select version from objects where id=?", object_id)
		versions[object_id] = row["version"] if row else 0
	return versions[object_id]

def rank_neighbours(project_id, object_id, scope, pos, handle):
	# The objects either side of 1-based position `pos` within the move's scope,
	# as (after, before) ids, for a client that sends a position rather than the
	# neighbour it dropped beside. They are counted in the scope rank_member
	# holds a neighbour to - the column, the lane and the parent alike - since a
	# neighbour counted elsewhere would be refused there, and the move would do
	# nothing.
	joins, conditions, joined, conditioned = rank_scope(scope)
	others = handle.rows("select o.id as id from objects o" + joins + " where o.project=? and o.id!=?" + conditions + " order by o.rank asc, o.created desc, o.id desc", *(joined + [project_id, object_id] + conditioned)) or []
	n = len(others)
	if pos < 1:
		pos = 1
	if pos > n + 1:
		pos = n + 1
	after = others[pos - 2]["id"] if pos >= 2 else None
	before = others[pos - 1]["id"] if (pos - 1) < n else None
	return after, before

def rank_beside(project_id, exclude_id, key, after, handle):
	# A key directly after (or before) `key` in the whole project's order: between
	# it and the next key any object holds, so no other object, in any column or
	# parent, can hold the key minted. A key minted between two neighbours of one
	# column alone may be one a card elsewhere holds, and two cards with one key
	# have no place between them.
	if after:
		row = handle.row("select min(rank) as r from objects where project=? and id!=? and rank>?", project_id, exclude_id, key)
		return rank_between(key, row["r"] if row else None)
	row = handle.row("select max(rank) as r from objects where project=? and id!=? and rank<?", project_id, exclude_id, key)
	return rank_between(row["r"] if row else None, key)

def rank_untie(project_id, exclude_id, anchor, ranks, versions, handle):
	# The anchor's key, after giving each object that shares it one of its own,
	# spread through the gap around it in the order lists show them. Each new key
	# is appended to ranks as {id, rank, version}, the object's version raised
	# for it (version_take). None if the anchor is not in the
	# project, or holds a key from before keys were canonical: such a key has no
	# place on the scale, and one minted beside it would sort after every such
	# key and could be one another object holds.
	row = handle.row("select rank from objects where id=? and project=?", anchor, project_id)
	if not row or not rank_canonical(row["rank"]):
		return None
	key = row["rank"]
	tied = handle.rows("select id from objects where project=? and id!=? and rank=? order by created desc, id desc", project_id, exclude_id, key) or []
	if len(tied) < 2:
		return key
	low = handle.row("select max(rank) as r from objects where project=? and id!=? and rank<?", project_id, exclude_id, key)
	high = handle.row("select min(rank) as r from objects where project=? and id!=? and rank>?", project_id, exclude_id, key)
	keys = rank_spread(low["r"] if low else None, high["r"] if high else None, len(tied))
	for t, k in zip(tied, keys):
		handle.execute("update objects set rank=? where id=?", k, t["id"])
		ranks.append({"id": t["id"], "rank": k, "version": version_take(versions, t["id"], handle)})
		if t["id"] == anchor:
			key = k
	return key

def move_place_check(object_id, after, before):
	# The error a move's neighbours give, or None: each one sent is the id of
	# another object. Whether it is still in the project is move_rank's to judge,
	# since one deleted since the board was read leaves the other.
	for anchor in [after, before]:
		if anchor == None or anchor == "":
			continue
		if type(anchor) != "string" or anchor == object_id:
			return {"key": "errors.invalid_value"}
	return None

# rank_scope(scope) -> (joins, conditions, join arguments, condition arguments):
# the SQL that keeps, of the objects o of a statement, those in a move's scope
# (see move_rank). The column or the lane for no value holds, beside the
# objects with none, those whose value no option of the field has for the
# moved object's class (scope's class), as clients draw them there: a deleted
# option's, or another class's.
def rank_scope(scope):
	joins = ""
	conditions = ""
	joined = []
	conditioned = []
	for field, value, alias in [(scope["field"], scope["value"], "c"), (scope["lane"], scope["row"], "l")]:
		if not field:
			continue
		joins += " left join \"values\" " + alias + " on " + alias + ".object=o.id and " + alias + ".field=?"
		joined.append(field)
		if value:
			conditions += " and coalesce(" + alias + ".value, '')=?"
			conditioned.append(value)
		else:
			conditions += (" and (coalesce(" + alias + ".value, '')='' or (exists (select 1 from fields f where f.project=o.project and f.class=? and f.id=? and f.fieldtype='enumerated')"
				+ " and not exists (select 1 from options n where n.project=o.project and n.class=? and n.field=? and n.id=" + alias + ".value)))")
			conditioned += [scope["class"], field, scope["class"], field]
	if scope["parent"] != None:
		conditions += " and o.parent=?"
		conditioned.append(scope["parent"])
	return joins, conditions, joined, conditioned

# rank_member(project_id, anchor, scope, handle) -> whether anchor is an object of
# the project in the move's scope: a neighbour moved to another column, lane or
# parent since the board was read is no neighbour there.
def rank_member(project_id, anchor, scope, handle):
	joins, conditions, joined, conditioned = rank_scope(scope)
	return handle.exists("select 1 from objects o" + joins + " where o.id=? and o.project=?" + conditions, *(joined + [anchor, project_id] + conditioned))

# rank_edge(project_id, object_id, key, scope, after, handle) -> a key past the
# project's last (after) or below its first, when the anchor holding key is the
# last or first object of the move's scope; else None. A drop at a column's end
# beside its last card would otherwise take the gap to the next key in the
# whole project, usually another column's, and each such drop halves it, so a
# column appended to grows its keys by a character every six or so drops. None
# too when the project's end holds a key no owner mints, which has no place on
# the scale.
def rank_edge(project_id, object_id, key, scope, after, handle):
	joins, conditions, joined, conditioned = rank_scope(scope)
	beyond = " and o.rank>?" if after else " and o.rank<?"
	if handle.exists("select 1 from objects o" + joins + " where o.project=? and o.id!=?" + beyond + conditions, *(joined + [project_id, object_id, key] + conditioned)):
		return None
	if after:
		row = handle.row("select max(rank) as r from objects where project=? and id!=?", project_id, object_id)
	else:
		row = handle.row("select min(rank) as r from objects where project=? and id!=? and typeof(rank)='text'", project_id, object_id)
	edge = row["r"] if row else None
	if not rank_valid(edge):
		return None
	return rank_between(edge, None) if after else rank_between(None, edge)

# rank_bound(key) -> whether a spread of keys may stand beside key: none, an
# integer from before keys were canonical, a key a copy takes, or text that
# sorts below or above every such key. Anything else, a key past RANK_LENGTH or
# off the alphabet, cannot be bisected, and is spread over itself.
def rank_bound(key):
	if key == None or type(key) != "string":
		return True
	return rank_valid(key) or key < "A" or key >= "{"

# rank_crowded(key) -> whether a spread must reach past key, the first key beyond
# one side of its window: one that cannot be bisected (rank_bound), or one past
# half of RANK_SPREAD, which lies among the long keys the drops grew there, so a
# spread stopping at it would be as long.
def rank_crowded(key):
	if key == None or type(key) != "string":
		return False
	return not rank_bound(key) or len(key) > development("ranks/spread", RANK_SPREAD) // 2

# rank_respread(project_id, ranks, versions, handle): when a key in ranks, the
# keys a move wrote as {id, rank, version}, is past RANK_SPREAD, give the
# objects around it new keys spread evenly through a wider gap, in the order
# lists show them (rank asc, created desc, id desc), so none is past half of
# RANK_SPREAD. Repeated drops into one gap halve it each time, and a key there
# grows by a character every six or so; past RANK_LENGTH a copy takes none, and
# would show the object first. Each long key is spread around on its own, since
# a move's keys may lie far apart - a neighbour's untie beside one, the moved
# object at the project's end - and the objects between them need no new keys.
# The objects taken are those holding the key and eight either side, a side
# doubling while the key just past it is crowded (rank_crowded), so a cluster
# of long keys on one side does not widen the other, and both doubling while
# the spread is still too long; a side stops at the project's end. Each key
# rewritten is added to ranks, or replaces the one there for its object, with
# the object's version raised for it (version_take). Runs in the move's
# transaction.
def rank_respread(project_id, ranks, versions, handle):
	longest = development("ranks/spread", RANK_SPREAD)
	limit = longest // 2
	for key in sorted([r["rank"] for r in ranks if type(r["rank"]) == "string" and len(r["rank"]) > longest]):
		# An earlier key's spread may have taken this one too.
		middle = handle.rows("select id, rank from objects where project=? and rank=? order by created desc, id desc", project_id, key) or []
		if not middle:
			continue
		lower = 8
		upper = 8
		window = None
		spread = None
		for _ in range(64):
			below = handle.rows("select id, rank from objects where project=? and rank<? order by rank desc, created asc, id asc limit ?", project_id, key, lower + 1) or []
			above = handle.rows("select id, rank from objects where project=? and rank>? order by rank asc, created desc, id desc limit ?", project_id, key, upper + 1) or []
			low = below[lower]["rank"] if len(below) > lower else None
			high = above[upper]["rank"] if len(above) > upper else None
			widen = rank_crowded(low)
			deepen = rank_crowded(high)
			if not widen and not deepen:
				window = list(reversed(below[:lower])) + list(middle) + list(above[:upper])
				spread = rank_spread(low if rank_valid(low) else None, high if rank_valid(high) else None, len(window))
				if (low == None and high == None) or max([len(k) for k in spread]) <= limit:
					break
				widen = low != None
				deepen = high != None
			if widen:
				lower *= 2
			if deepen:
				upper *= 2
		if not window:
			continue
		written = {}
		for i, r in enumerate(ranks):
			written[r["id"]] = i
		for o, k in zip(window, spread):
			if o["rank"] == k:
				continue
			handle.execute("update objects set rank=? where id=?", k, o["id"])
			version = version_take(versions, o["id"], handle)
			if o["id"] in written:
				ranks[written[o["id"]]]["rank"] = k
				ranks[written[o["id"]]]["version"] = version
			else:
				written[o["id"]] = len(ranks)
				ranks.append({"id": o["id"], "rank": k, "version": version})

# rank_broadcast(project_id, ranks, now, user_id, events): add to events, for
# events_commit, the object/ranks events that tell subscribers the keys a move
# wrote, at most RANK_CHUNK in each, with the owner's time for the move. Each
# entry carries its object's version, and a copy holding a later change of the
# object skips it.
def rank_broadcast(project_id, ranks, now, user_id, events):
	chunk = development("ranks/chunk", RANK_CHUNK)
	for start in range(0, len(ranks), chunk):
		events.append({"event": "object/ranks", "data": {
			"project": project_id, "ranks": ranks[start:start + chunk], "user": user_id, "updated": now,
		}})

# move_rank(project_id, object_id, scope, place, moved, versions, handle) ->
# every key the move writes, as {id, rank, version} rows: object_id's, any a
# neighbour's tie took and any spread again around them, each with its
# object's version for the move (version_take). scope is where the move puts
# the object, as {"field", "value", "lane", "row", "parent", "class"}: the
# board's field and the value it takes there, its lane field and that value,
# each "" where the move names none, the parent whose children it goes among,
# None for none, and the object's class, whose options say which values the
# column or lane for no value holds (rank_scope). place holds after and
# before, the objects it was dropped directly
# after and before, and the key goes beside the first of them still in that
# scope: one deleted or moved elsewhere since the board was read leaves the
# other. Beside the scope's last object, or above its first, it goes past the
# project's last key or below its first (rank_edge), but only when the drop
# named no neighbour on the far side: a list that draws other scopes' objects
# between its own, a filtered or grouped one, sends both, and the object goes
# between them. A client that predates them sends rank, a 1-based position
# within scope. With no neighbour, a move to another column (moved) goes to
# the end, and anything else keeps its key. Every read and write is the move's
# transaction's (handle).
def move_rank(project_id, object_id, scope, place, moved, versions, handle):
	# Fault point "fail/mint": the key cannot be minted, and the move fails.
	if development("fail/mint", False):
		fail("the key is not minted by the fault point fail/mint")
	after = place.get("after") or None
	before = place.get("before") or None
	rank = place.get("rank")
	if after == None and before == None and rank != None:
		after, before = rank_neighbours(project_id, object_id, scope, int(rank), handle)
		if after == None and before == None:
			moved = True
	ranks = []
	key = None
	for anchor, beside, far in [(after, True, before), (before, False, after)]:
		if anchor == None or not rank_member(project_id, anchor, scope, handle):
			continue
		found = rank_untie(project_id, object_id, anchor, ranks, versions, handle)
		if found != None:
			key = (rank_edge(project_id, object_id, found, scope, beside, handle) if far == None else None) or rank_beside(project_id, object_id, found, beside, handle)
			break
	if key == None and moved:
		key = rank_after_all(project_id, object_id, handle)
	if key != None:
		handle.execute("update objects set rank=? where id=?", key, object_id)
		ranks.append({"id": object_id, "rank": key, "version": version_take(versions, object_id, handle)})
	rank_respread(project_id, ranks, versions, handle)
	return ranks

def rank_after_all(project_id, exclude_id, handle):
	# Anchor on the project-wide max, not a per-scope max: departed cards keep
	# their keys, so a per-scope increment can re-mint one (#53). Project max >=
	# any scope's last.
	if exclude_id != None:
		row = handle.row("select max(rank) as r from objects where project=? and id!=?", project_id, exclude_id)
	else:
		row = handle.row("select max(rank) as r from objects where project=?", project_id)
	return rank_between(row["r"] if (row and row["r"]) else None, None)

def database_upgrade(version):
	if version == 2:
		# Drop the broadcast tables left in the app data DB when broadcast state moved
		# to the per-app system DB - stale copies mislead diagnosis.
		for table in ["sequence", "log", "acknowledged", "received"]:
			mochi.db.execute("drop table if exists " + table)
	if version == 3 or version == 4 or version == 5:
		# Attachments move from core's store into this database (shared library). Both
		# calls are idempotent, so the step is safe under any of these numbers.
		attachment_schema_create()
		attachment_migrate()
	if version == 6:
		# links is filtered by project on export, reconcile, delete and purge.
		mochi.db.execute("create index if not exists links_project on links(project)")
		columns = [c["name"] for c in mochi.db.table("projects")]
		# The owner identity was inferred from subscriber ordering; it is now
		# recorded, backfilled from core's record of the project's creator.
		if "identity" not in columns:
			mochi.db.execute("alter table projects add column identity text not null default ''")
		# The access level the owner last confirmed, so a replica stays
		# readable while the owner is unreachable.
		if "access" not in columns:
			mochi.db.execute("alter table projects add column access text not null default ''")
		for row in mochi.db.rows("select id from projects where owner=1 and identity=''") or []:
			creator = project_creator(row["id"])
			if creator:
				mochi.db.execute("update projects set identity=? where id=?", creator, row["id"])
	if version == 7:
		# When the owner was last asked for this user's level, so a view asks
		# again at most once a minute (schedule_access). Idempotent via the
		# column list.
		if "checked" not in [c["name"] for c in mochi.db.table("projects")]:
			mochi.db.execute("alter table projects add column checked integer not null default 0")
	if version == 8:
		# The chunks of an owner's sync batch a subscriber holds, so it marks a
		# replica populated only once every chunk of one sync has landed.
		mochi.db.execute("create table if not exists chunks ( project text not null, sync text not null, chunk integer not null, created integer not null default 0, primary key ( project, sync, chunk ) )")
	if version == 9:
		# What a resync that runs past its own call may still prune: the rows
		# the replica held before the pull began that no part has named yet, so
		# the continuation that takes its last part reconciles deletions.
		mochi.db.execute("create table if not exists holdings ( project text not null, pull text not null, list text not null, key text not null, primary key ( project, pull, list, key ) )")
	if version == 10:
		# Attachment rows name the kind of thing they belong to; the rows filed
		# on a comment's id become the comment's. An id an object holds too came
		# from a peer's choice, as did the comment's author and any remote row's
		# creator, so its rows stay the object's.
		attachment_schema_kind()
		mochi.db.execute("update attachments set kind='comment' where object in (select id from comments) and object not in (select id from objects)")
	if version == 11:
		# A level is a ceiling (access_ceiling). Each subject an earlier
		# access/set or create gave one allow is re-set at the highest level it
		# is allowed, so a group's, "+"'s or "*"'s broader grant no longer
		# reaches it.
		for row in mochi.db.rows("select id from projects where owner=1") or []:
			access_rewrite("project/" + row["id"])
	if version == 12:
		# The key index leads with the project: a move reads the gap beside a key
		# within one project, and the list reads one project in key order. With
		# the rank alone, each read scanned the project's rows.
		mochi.db.execute("drop index if exists objects_rank")
		mochi.db.execute("create index if not exists objects_rank on objects(project, rank)")
	if version == 13:
		# Each object counts the changes its owner makes to it (version_take),
		# which every event and answer that writes the object carries, so a
		# copy orders two changes made in one second and a key re-spread
		# after an answer was read. Rows from before start at none.
		if "version" not in [c["name"] for c in mochi.db.table("objects")]:
			mochi.db.execute("alter table objects add column version integer not null default 0")
		# A group's "No access" is one "*" deny, which core takes as a veto over
		# every group's grant on the project (access_ceiling).
		for row in mochi.db.rows("select id from projects where owner=1") or []:
			access_veto("project/" + row["id"])
	if version == 14:
		# When each subscriber was last sent the whole project, so a repeated
		# subscribe inside snapshot_seconds is not answered with another
		# (event_subscribe). Rows from before were sent none.
		if "sent" not in [c["name"] for c in mochi.db.table("subscribers")]:
			mochi.db.execute("alter table subscribers add column sent integer not null default 0")
	if version == 15:
		# objects.rank holds fractional-index keys, text, but was declared an
		# integer; the keys from before keys were canonical become canonical
		# ones in the order they had (rank_rebuild).
		if [c["type"].lower() for c in mochi.db.table("objects") if c["name"] == "rank"] != ["text"]:
			rank_rebuild()
	if version == 16:
		# A view's own columns of a list ("class", "id"), apart from its
		# fields, so a field whose id is "class" or "id" no longer switches
		# them on; and the name of a request's repository, so a member who does
		# not hold the repository still sees what it names.
		if "show" not in [c["name"] for c in mochi.db.table("views")]:
			mochi.db.execute("alter table views add column show text not null default ''")
		if "name" not in [c["name"] for c in mochi.db.table("requests")]:
			mochi.db.execute("alter table requests add column name text not null default ''")
	if version == 17:
		# When each identity was last sent the whole project and last renamed
		# in its roster (event_subscribe), apart from the subscriber row an
		# unsubscribe deletes, so leaving and joining again resets neither
		# window. The times the subscriber rows held carry over.
		mochi.db.execute("create table if not exists pacing ( project text not null, id text not null, sent integer not null default 0, named integer not null default 0, primary key ( project, id ) )")
		if "sent" in [c["name"] for c in mochi.db.table("subscribers")]:
			mochi.db.execute("insert or ignore into pacing ( project, id, sent ) select project, id, sent from subscribers where sent>0")
			mochi.db.execute("alter table subscribers drop column sent")
	if version == 18:
		# The members whose place in an owned project's roster changed since
		# its members were last told, so one member/roster broadcast a window
		# carries them all (roster_change).
		mochi.db.execute("create table if not exists roster ( project text not null, id text not null, primary key ( project, id ) )")

# Create database with all its tables
def database_create():
	# 1. projects - the container, a Mochi entity
	mochi.db.execute("""create table if not exists projects (
		id text primary key,
		name text not null,
		description text not null default '',
		prefix text not null default 'PROJ',
		owner integer not null default 1,
		server text not null default '',
		fingerprint text not null default '',
		template text not null default '',
		template_version integer not null default 0,
		created integer not null,
		updated integer not null,
		synced integer not null default 0,
		populated integer not null default 1,
		identity text not null default '',
		access text not null default '',
		checked integer not null default 0
	)""")
	mochi.db.execute("create index if not exists projects_fingerprint on projects(fingerprint)")

	# 2. subscribers - subscribers to owned projects, and on a replica its
	# owner's roster
	mochi.db.execute("""create table if not exists subscribers (
		project text not null references projects(id),
		id text not null,
		name text not null default '',
		subscribed integer not null,
		primary key (project, id)
	)""")
	mochi.db.execute("create index if not exists subscribers_id on subscribers(id)")
	# When each identity was last sent the whole project and last renamed in
	# its roster, which an unsubscribe leaves in place (event_subscribe)
	mochi.db.execute("create table if not exists pacing ( project text not null, id text not null, sent integer not null default 0, named integer not null default 0, primary key ( project, id ) )")
	# The members whose place in an owned project's roster changed since its
	# members were last told (roster_change)
	mochi.db.execute("create table if not exists roster ( project text not null, id text not null, primary key ( project, id ) )")

	# 3. classes - object classes (Task, Subproject, Pull Request, etc.)
	mochi.db.execute("""create table if not exists classes (
		project text not null references projects(id),
		id text not null,
		name text not null,
		rank integer not null default 0,
		requests text not null default '',
		title text not null default '',
		primary key (project, id)
	)""")
	mochi.db.execute("create index if not exists classes_project on classes(project)")

	# 4. hierarchy - hierarchy rules (what can be parent of what)
	mochi.db.execute("""create table if not exists hierarchy (
		project text not null references projects(id),
		class text not null,
		parent text not null default '',
		primary key (project, class, parent),
		foreign key (project, class) references classes(project, id)
	)""")
	mochi.db.execute("create index if not exists hierarchy_project on hierarchy(project)")

	# 5. fields - field definitions per class
	mochi.db.execute("""create table if not exists fields (
		project text not null references projects(id),
		class text not null,
		id text not null,
		name text not null,
		fieldtype text not null,
		flags text not null default '',
		multi integer not null default 0,
		rank integer not null default 0,
		min text not null default '',
		max text not null default '',
		pattern text not null default '',
		minlength integer not null default 0,
		maxlength integer not null default 0,
		prefix text not null default '',
		suffix text not null default '',
		format text not null default '',
		card integer not null default 1,
		position text not null default '',
		rows integer not null default 1,
		primary key (project, class, id),
		foreign key (project, class) references classes(project, id)
	)""")
	mochi.db.execute("create index if not exists fields_project on fields(project)")
	mochi.db.execute("create index if not exists fields_class on fields(project, class)")

	# 6. options - enumerated options for enumerated fields
	mochi.db.execute("""create table if not exists options (
		project text not null references projects(id),
		class text not null,
		field text not null,
		id text not null,
		name text not null,
		colour text not null default '',
		icon text not null default '',
		rank integer not null default 0,
		primary key (project, class, field, id),
		foreign key (project, class, field) references fields(project, class, id)
	)""")
	mochi.db.execute("create index if not exists options_field on options(project, class, field)")

	# 7. views - board and list configurations; show lists the columns of its
	# own a list view draws ("class", "id"), apart from the fields it shows
	mochi.db.execute("""create table if not exists views (
		project text not null references projects(id),
		id text not null,
		name text not null,
		viewtype text not null default 'board',
		filter text not null default '',
		columns text not null default '',
		rows text not null default '',
		sort text not null default '',
		direction text not null default 'asc',
		rank integer not null default 0,
		border text not null default '',
		show text not null default '',
		primary key (project, id)
	)""")
	mochi.db.execute("create index if not exists views_project on views(project)")

	# 8. view_classes - which classes appear in a view (empty = all classes)
	mochi.db.execute("""create table if not exists view_classes (
		project text not null,
		view text not null,
		class text not null,
		primary key (project, view, class),
		foreign key (project, view) references views(project, id),
		foreign key (project, class) references classes(project, id)
	)""")

	# 9. view_fields - which fields appear in a view
	mochi.db.execute("""create table if not exists view_fields (
		project text not null,
		view text not null,
		field text not null,
		rank integer not null default 0,
		primary key (project, view, field),
		foreign key (project, view) references views(project, id)
	)""")

	# 10. objects - the actual tasks, epics, etc.
	mochi.db.execute("""create table if not exists objects (
		id text primary key,
		project text not null references projects(id),
		class text not null,
		number integer not null,
		parent text not null default '',
		created integer not null,
		updated integer not null,
		version integer not null default 0,
		rank text not null default '',
		foreign key (project, class) references classes(project, id)
	)""")
	mochi.db.execute("create index if not exists objects_project on objects(project)")
	mochi.db.execute("create index if not exists objects_class on objects(project, class)")
	mochi.db.execute("create index if not exists objects_number on objects(project, number)")
	mochi.db.execute("create index if not exists objects_parent on objects(parent)")
	mochi.db.execute("create index if not exists objects_rank on objects(project, rank)")
	mochi.db.execute("create index if not exists objects_created on objects(created)")
	mochi.db.execute("create index if not exists objects_updated on objects(updated)")

	# 11. links - links between objects (blocks, relates to, duplicates, etc.)
	mochi.db.execute("""create table if not exists links (
		project text not null references projects(id),
		source text not null references objects(id),
		target text not null references objects(id),
		linktype text not null,
		created integer not null,
		primary key (source, target, linktype)
	)""")
	mochi.db.execute("create index if not exists links_source on links(source)")
	mochi.db.execute("create index if not exists links_target on links(target)")
	mochi.db.execute("create index if not exists links_project on links(project)")

	# 12. values - field values on objects
	mochi.db.execute("""create table if not exists "values" (
		object text not null references objects(id),
		field text not null,
		value text not null default '',
		primary key (object, field)
	)""")
	mochi.db.execute("create index if not exists values_object on \"values\"(object)")
	mochi.db.execute("create index if not exists values_owner on \"values\"(value) where field='owner'")

	# 13. comments - comments on objects
	mochi.db.execute("""create table if not exists comments (
		id text primary key,
		object text not null references objects(id),
		parent text not null default '',
		author text not null,
		name text not null,
		content text not null,
		created integer not null,
		edited integer not null default 0
	)""")
	mochi.db.execute("create index if not exists comments_object on comments(object)")
	mochi.db.execute("create index if not exists comments_parent on comments(parent)")
	mochi.db.execute("create index if not exists comments_created on comments(created)")

	# 14. activity - activity history on objects
	mochi.db.execute("""create table if not exists activity (
		id text primary key,
		object text not null references objects(id),
		user text not null,
		action text not null,
		field text not null default '',
		oldvalue text not null default '',
		newvalue text not null default '',
		created integer not null
	)""")
	mochi.db.execute("create index if not exists activity_object on activity(object)")
	mochi.db.execute("create index if not exists activity_created on activity(created)")

	# 15. watchers - users subscribed to object updates
	mochi.db.execute("""create table if not exists watchers (
		object text not null references objects(id),
		user text not null,
		created integer not null,
		primary key (object, user)
	)""")
	mochi.db.execute("create index if not exists watchers_user on watchers(user)")

	# 16. requests - merge requests (and future request types) attached to
	# objects; name is the name of the repository the request names, as its
	# creator's server knew it
	mochi.db.execute("""create table if not exists requests (
		id text primary key,
		object text not null references objects(id),
		type text not null default '',
		repository text not null default '',
		source text not null default '',
		target text not null default '',
		status text not null default 'open',
		title text not null default '',
		description text not null default '',
		draft integer not null default 0,
		created integer not null,
		updated integer not null,
		name text not null default ''
	)""")
	mochi.db.execute("create index if not exists requests_object on requests(object)")

	# 17. chunks - the chunks of an owner's sync batch a subscriber holds
	mochi.db.execute("create table if not exists chunks ( project text not null, sync text not null, chunk integer not null, created integer not null default 0, primary key ( project, sync, chunk ) )")

	# 18. holdings - what a resync that runs past its own call may still prune
	mochi.db.execute("create table if not exists holdings ( project text not null, pull text not null, list text not null, key text not null, primary key ( project, pull, list, key ) )")

	# Attachments now live in this database, owned by the shared library.
	attachment_schema_create()
	attachment_schema_kind()

# Row write helpers: merge upserts, set partially updates, remove deletes.
# set/remove take a raw WHERE clause (no "where" keyword) + args. handle
# is an open
# mochi.db.transaction(); statements without it are outside that transaction.
#
# guard, when given, is a condition and its arguments the row is written under,
# checked in the same statement: a pull's part names the parent a row's foreign
# key needs, and a purge beside it could remove that parent between a separate
# check and the write.
#
# Each answers whether it wrote. One whose values include a list, a tuple or a
# dict writes nothing: core spreads a sequence over the placeholders, so a
# peer's array (decoded as a tuple, a json.decode'd one as a list) in a row
# would shift every value after it into the next column, the project's
# included, and land the row in another project.
def row_merge(table, keys, row, handle=None, guard=None):
	cols = list(row)
	fields = [c for c in cols if c not in keys]
	conflict = "do update set " + ", ".join(["\"" + c + "\"=excluded.\"" + c + "\"" for c in fields]) if fields else "do nothing"
	params = [row[c] for c in cols]
	if guard:
		values = "select " + ", ".join(["?" for c in cols]) + " where " + guard[0]
		params = params + list(guard[1])
	else:
		values = "values (" + ", ".join(["?" for c in cols]) + ")"
	if not flat(table, params):
		return False
	sql = "insert into \"" + table + "\" (" + ", ".join(["\"" + c + "\"" for c in cols]) + ") " + values + " on conflict (" + ", ".join(["\"" + k + "\"" for k in keys]) + ") " + conflict
	if handle:
		handle.execute(sql, *params)
	else:
		mochi.db.execute(sql, *params)
	return True

def row_set(table, where, args, updates, handle=None):
	fields = list(updates)
	params = [updates[c] for c in fields] + list(args)
	if not flat(table, params):
		return False
	(handle or mochi.db).execute("update \"" + table + "\" set " + ", ".join(["\"" + c + "\"=?" for c in fields]) + " where (" + where + ")", *params)
	return True

def row_remove(table, where, args, handle=None):
	if not flat(table, args):
		return False
	sql = "delete from \"" + table + "\" where (" + where + ")"
	if handle:
		handle.execute(sql, *args)
	else:
		mochi.db.execute(sql, *args)
	return True

# flat(table, parameters) -> whether every parameter binds one placeholder: none
# is a list, a tuple or a dict. One that is not is logged and the statement
# refused.
def flat(table, parameters):
	for value in parameters:
		if type(value) in ("list", "tuple", "dict"):
			mochi.log.debug("Refusing a write to %s: a %s parameter", table, type(value))
			return False
	return True

def object_merge(row, guard=None):
	row_merge("objects", ["id"], row, None, guard)

def object_set(object_id, updates, handle=None):
	row_set("objects", "id=?", [object_id], updates, handle)

def value_merge(object_id, field, value, handle=None):
	if not flat("values", [object_id, field, value]):
		return False
	(handle or mochi.db).execute("insert into \"values\" ( object, field, value ) values ( ?, ?, ? ) on conflict ( object, field ) do update set value=excluded.value", object_id, field, value)
	return True

def comment_merge(row, guard=None):
	row_merge("comments", ["id"], row, None, guard)

def comment_set(comment_id, updates):
	row_set("comments", "id=?", [comment_id], updates)

def comment_remove(comment_id):
	mochi.db.execute("delete from comments where id=?", comment_id)

# True if this object/comment id already exists under a DIFFERENT project. Used
# to reject subscriber-path writes (schema apply, cascade deletes) that a
# malicious project owner could aim at the local user's OTHER projects by naming
# a colliding global id.
def object_bound(project_id, object_id):
	"""Does object_id belong to project_id? The forwarding branches write the
	owner's answer into the local replica by object id alone; an owner who
	mints an id colliding with one of our own projects' objects could
	otherwise have our own update rewrite or delete that row."""
	return type(object_id) == "string" and object_id != "" and mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id)

# An object or comment id is also foreign when the other table holds it, in any
# project: attachments and everything else keyed on a bare id would treat the
# new row as that one.
def foreign_object(object_id, project_id):
	if not object_id:
		return False
	if mochi.db.exists("select 1 from comments where id=?", object_id):
		return True
	row = mochi.db.row("select project from objects where id=?", object_id)
	return row != None and row["project"] != project_id

def foreign_comment(comment_id, project_id):
	if not comment_id:
		return False
	if mochi.db.exists("select 1 from objects where id=?", comment_id):
		return True
	row = mochi.db.row("select o.project from comments c join objects o on c.object=o.id where c.id=?", comment_id)
	return row != None and row["project"] != project_id

# Whether value is an id in the shape mochi.uid() mints.
def identifier(value):
	return type(value) == "string" and mochi.text.valid(value, "id")

# Whether an object or a comment, in any project of this database, holds id.
# A new comment under such an id would be treated as that row by attachments
# and everything else keyed on a bare id.
def identifier_held(id):
	return mochi.db.exists("select 1 from objects where id=? union all select 1 from comments where id=?", id, id)

def foreign_request(request_id, project_id):
	if not request_id:
		return False
	row = mochi.db.row("select o.project from requests r join objects o on r.object=o.id where r.id=?", request_id)
	return row != None and row["project"] != project_id

# A comment id alone says nothing about its project; binding it to an object
# already checked against the routed project settles it.
def comment_bound(comment_id, object_id):
	if not comment_id or not object_id:
		return False
	return mochi.db.exists("select 1 from comments where id=? and object=?", comment_id, object_id)

# Both endpoints must be objects in this project: links are keyed (source,
# target, linktype) without the project, so a foreign row would overwrite
# another project's link.
def link_endpoints_bound(project_id, source, target):
	if not source or not target:
		return False
	if not mochi.db.exists("select 1 from objects where id=? and project=?", source, project_id):
		return False
	return mochi.db.exists("select 1 from objects where id=? and project=?", target, project_id)

# Whether an attachment owner, container of that kind, sits in this project:
# an object of it, or a comment on one of its objects. A comment's attachments
# are never judged as an object's, or the reverse.
def container_in_project(container, kind, project_id):
	if not container:
		return False
	if kind == "object":
		return mochi.db.exists("select 1 from objects where id=? and project=?", container, project_id)
	if kind == "comment":
		return mochi.db.exists("select 1 from comments c join objects o on o.id=c.object where c.id=? and o.project=?", container, project_id)
	return False

# attachment_delete keys on the attachment id alone, across every project in
# this database, so the id is not proof of anything on its own. Resolve the
# attachment's own owner and require it to sit in this project.
def attachment_in_project(attachment_id, project_id):
	attachment = attachment_row(attachment_id)
	if not attachment:
		return False
	return container_in_project(attachment["object"], attachment.get("kind", "object"), project_id)

def values_remove_object(object_id):
	mochi.db.execute("delete from \"values\" where object=?", object_id)

def comments_remove_object(object_id):
	mochi.db.execute("delete from comments where object=?", object_id)

# Remove every local row of a project - physical deletes, not tombstones, which
# would make a later re-subscribe skip rows still present and come back as an
# empty shell (#466). Used only by whole-project cleanup paths. Children before
# parents for the foreign keys.
def purge_project(project_id):
	# A pull of the project under way stops first: it looks for its own row in
	# holdings before and after each part it applies (schema_current).
	mochi.db.execute("delete from holdings where project=?", project_id)
	# Attachments next: they are addressed through the comment and object rows
	# below, so clearing them afterwards finds nothing. Mirrors purge_crm.
	delete_project_comment_attachments(project_id)
	objects = [obj["id"] for obj in (mochi.db.rows("select id from objects where project=?", project_id) or [])]
	for object_id in objects:
		attachment_clear(object_id)  # attachment-ok: callers purge a project its owner deleted, or a replica the project withdrew (sender is the project)
	# The notifications about its items, which would link to a page that is
	# gone, and those filed under the project itself before they were filed by
	# item.
	notifications_forget(objects + [project_id])
	# The rows go in one transaction. A part a pull applies beside the purge
	# then lands wholly before it, and goes with the rest, or wholly after,
	# where every row it writes needs a parent that is gone (schema_merge's
	# guards) and is not written. Interleaved, a child landing between its own
	# table's delete and its parent's made the parent's fail on its foreign key.
	# The attachments a part stored after the clearing above go here too.
	# Fault point "hold/purge": the seconds the purge waits before its
	# transaction, so a flow lands a part of a pull there.
	development_hold("hold/purge")
	handle = mochi.db.transaction()
	handle.execute("delete from holdings where project=?", project_id)
	handle.execute("delete from attachments where entity!='' and ((kind='object' and object in (select id from objects where project=?)) or (kind='comment' and object in (select c.id from comments c join objects o on o.id=c.object where o.project=?)))", project_id, project_id)
	handle.execute("delete from requests where object in (select id from objects where project=?)", project_id)
	handle.execute("delete from watchers where object in (select id from objects where project=?)", project_id)
	handle.execute("delete from activity where object in (select id from objects where project=?)", project_id)
	handle.execute("delete from comments where object in (select id from objects where project=?)", project_id)
	handle.execute("delete from \"values\" where object in (select id from objects where project=?)", project_id)
	handle.execute("delete from links where project=?", project_id)
	handle.execute("delete from objects where project=?", project_id)
	handle.execute("delete from view_fields where project=?", project_id)
	handle.execute("delete from view_classes where project=?", project_id)
	handle.execute("delete from views where project=?", project_id)
	handle.execute("delete from options where project=?", project_id)
	handle.execute("delete from fields where project=?", project_id)
	handle.execute("delete from hierarchy where project=?", project_id)
	handle.execute("delete from classes where project=?", project_id)
	handle.execute("delete from subscribers where project=?", project_id)
	handle.execute("delete from pacing where project=?", project_id)
	handle.execute("delete from roster where project=?", project_id)
	handle.execute("delete from chunks where project=?", project_id)
	handle.execute("delete from projects where id=?", project_id)
	handle.commit()

# ============================================================================
# Templates
# ============================================================================

def safe_int(value, default=0):
	"""Convert value to int, returning default if not a valid integer."""
	s = str(value) if value else ""
	if not s:
		return default
	if s[0] == "-":
		return int(s) if decimal(s[1:]) else default
	return int(s) if decimal(s) else default

def check_length(value, max_len):
	"""Return True if value is longer than max_len characters. A Starlark len()
	counts bytes, which would refuse a name in Chinese at a third of the
	length a Latin one may have."""
	return value != None and text_length(str(value)) > max_len

# text_length(text) -> how many characters text holds, as a limit stated to
# users counts them.
def text_length(text):
	return len(list(text.codepoints()))

# text_cut(text, length) -> text cut to at most length characters, never
# inside one: a Starlark slice counts bytes, and in any script but Latin ends
# inside a character, which every surface then shows as a replacement mark.
def text_cut(text, length):
	return mochi.text.cut(text, length)

# user_language() -> the user's BCP 47 language tag, lower-cased, as core
# resolves its own labels (mochi.app.language). A template written in another
# language stays in it for good.
def user_language():
	return mochi.app.language()

# Strip the trailing hyphen-separated subtag. Mirrors core's strip_subtag.
def strip_subtag(lang):
	i = lang.rfind("-")
	if i < 0:
		return ""
	return lang[:i]

# Build the BCP 47 fallback chain for a language tag, as core resolves its own
# labels (language_fallbacks in core/server/labels.go): the tag, then the
# catalogue core redirects a variant to where stripping a subtag would not reach
# it (zh-hk and yue read zh-hant, es-ar reads es-419, nn reads nb), then parents
# one subtag at a time, always ending with "en". The resolver caller skips
# uninstalled tags. redirects is core's variant_redirects;
# claude/scripts/test_i18n_glossary.py holds the two together.
def language_fallbacks(lang):
	redirects = {"en-ph": "en-us", "zh-hk": "zh-hant", "yue": "zh-hant", "es-ar": "es-419", "nn": "nb"}
	lang = lang.strip().lower() if lang else ""
	if lang == "" or lang == "en":
		return ["en"]
	chain = [lang]
	parent = lang
	if lang in redirects:
		parent = redirects[lang]
		chain.append(parent)
	parent = strip_subtag(parent)
	for _ in range(8):
		if parent == "" or parent == "en":
			break
		chain.append(parent)
		parent = strip_subtag(parent)
	chain.append("en")
	return chain

# Parse the [labels] section of an INI string into a dict. Comments (# or ;)
# and lines outside [labels] are ignored. Last value wins within one file.
def parse_labels_conf(text):
	out = {}
	in_section = False
	for raw in text.split("\n"):
		line = raw.strip()
		if line == "" or line.startswith("#") or line.startswith(";"):
			continue
		if line.startswith("[") and line.endswith("]"):
			in_section = (line == "[labels]")
			continue
		if not in_section:
			continue
		eq = line.find("=")
		if eq < 0:
			continue
		key = line[:eq].strip()
		val = line[eq+1:].strip()
		if key:
			out[key] = val
	return out

# Load and merge labels for a template across the language fallback chain.
# Returns {key: value}; first language in the chain wins, so a French entry
# overrides English when both exist. Missing files are skipped silently.
def template_labels(template_id, lang):
	if not template_id or ".." in template_id or "/" in template_id:
		return {}
	available = {}
	files = mochi.app.asset.list("templates/" + template_id + "/labels") or []
	for f in files:
		if f.endswith(".conf"):
			tag = f[:-5].lower()
			available[tag] = f
	merged = {}
	for tag in language_fallbacks(lang):
		if tag not in available:
			continue
		content = mochi.app.asset.read("templates/" + template_id + "/labels/" + available[tag])
		if not content:
			continue
		parsed = parse_labels_conf(str(content))
		for k, v in parsed.items():
			if k not in merged:
				merged[k] = v
	return merged

# Replace {labels.X} placeholders in a string. Missing keys are left literal
# so the bug is visible rather than silently producing English fallback text.
def substitute_labels(text, labels):
	if not text or "{labels." not in text:
		return text
	for k, v in labels.items():
		ph = "{labels." + k + "}"
		if ph in text:
			text = text.replace(ph, v)
	if "{labels." in text:
		mochi.log.debug("Unresolved template label placeholder in: " + text)
	return text

# Get available project templates from JSON files. Resolves template_name and
# template_description against `lang` so the picker shows localised entries.
def get_templates(lang="en"):
	templates = {}
	files = mochi.app.asset.list("templates") or []
	for filename in files:
		if filename.endswith(".json"):
			content = mochi.app.asset.read("templates/" + filename)
			if content:
				data = json.decode(str(content))
				labels = template_labels(data["id"], lang)
				templates[data["id"]] = {
					"id": data["id"],
					"name": substitute_labels(data["name"], labels),
					"description": substitute_labels(data.get("description", ""), labels),
					"icon": data.get("icon", ""),
					"version": data.get("version", 1),
					# Class ids with their display names, so clients can name a
					# backup's object classes instead of showing raw ids.
					"classes": [{"id": c["id"], "name": substitute_labels(c.get("name", c["id"]), labels)} for c in data.get("classes", [])],
				}
	return templates

# Apply a template from JSON or from data. template_id selects the labels
# directory for {labels.X} substitution; without it literal strings pass through
# unchanged.
def apply_template(project_id, template_id, data=None, lang="en", handle=None):
	# Load template JSON from file if no data provided
	if not data:
		if not template_id or ".." in template_id or "/" in template_id:
			return
		content = mochi.app.asset.read("templates/" + template_id + ".json")
		data = json.decode(str(content))

	# Load labels once and apply substitution to every user-facing name
	labels = template_labels(template_id, lang) if template_id else {}

	# Create classes
	for t in data.get("classes", []):
		row_merge("classes", ["project", "id"], {"project": project_id, "id": t["id"], "name": substitute_labels(t["name"], labels), "rank": t.get("rank", 0), "requests": t.get("requests", ""), "title": t.get("title", "title")}, handle)

	# Set hierarchy for each class
	for cls_id, parents in data.get("hierarchy", {}).items():
		for parent in parents:
			row_merge("hierarchy", ["project", "class", "parent"], {"project": project_id, "class": cls_id, "parent": parent}, handle)

	# Create fields for each class
	for cls_id, fields in data.get("fields", {}).items():
		for f in fields:
			row_merge("fields", ["project", "class", "id"], {"project": project_id, "class": cls_id, "id": f["id"], "name": substitute_labels(f["name"], labels), "fieldtype": f.get("fieldtype", "text"), "flags": f.get("flags", ""), "multi": f.get("multi", 0), "rank": f.get("rank", 0), "min": f.get("min", ""), "max": f.get("max", ""), "pattern": f.get("pattern", ""), "minlength": f.get("minlength", 0), "maxlength": f.get("maxlength", 0), "prefix": f.get("prefix", ""), "suffix": f.get("suffix", ""), "format": f.get("format", ""), "card": f.get("card", 0), "position": f.get("position", ""), "rows": f.get("rows", 1)}, handle)

	# Create options for each class's enumerated fields
	for cls_id, class_options in data.get("options", {}).items():
		for field_id, field_options in class_options.items():
			for opt in field_options:
				row_merge("options", ["project", "class", "field", "id"], {"project": project_id, "class": cls_id, "field": field_id, "id": opt["id"], "name": substitute_labels(opt["name"], labels), "colour": opt.get("colour", "#94a3b8"), "icon": opt.get("icon", ""), "rank": opt.get("rank", 0)}, handle)

	# Create views
	for i, v in enumerate(data.get("views", [])):
		row_merge("views", ["project", "id"], {"project": project_id, "id": v["id"], "name": substitute_labels(v["name"], labels), "viewtype": v.get("viewtype", "board"), "filter": v.get("filter", ""), "columns": v.get("columns", ""), "rows": v.get("rows", ""), "sort": v.get("sort", ""), "direction": v.get("direction", "asc"), "rank": i, "border": v.get("border", ""), "show": view_show(v.get("show")) or ""}, handle)
		# Add view classes if specified
		for vclass in v.get("classes", []):
			row_merge("view_classes", ["project", "view", "class"], {"project": project_id, "view": v["id"], "class": vclass}, handle)
		# Add fields
		fields = v.get("fields", "").split(",")
		for j, field in enumerate(fields):
			if field.strip():
				row_merge("view_fields", ["project", "view", "field"], {"project": project_id, "view": v["id"], "field": field.strip(), "rank": j}, handle)

# Snapshot the project design as template JSON. Holds literal strings, not
# {labels.X} placeholders, so design/import writes them verbatim. Shared by
# design/export and data/export.
def design_export(project_id):

	# Read classes
	classes = []
	class_rows = mochi.db.rows("select id, name, rank, requests, title from classes where project=? order by rank", project_id) or []
	for c in class_rows:
		classes.append({
			"id": c["id"],
			"name": c["name"],
			"rank": c["rank"],
			"requests": c["requests"],
			"title": c["title"],
		})

	# Read hierarchy
	hierarchy = {}
	for c in class_rows:
		parents = mochi.db.rows("select parent from hierarchy where project=? and class=?", project_id, c["id"]) or []
		if parents:
			hierarchy[c["id"]] = [p["parent"] for p in parents]

	# Read fields
	fields = {}
	for c in class_rows:
		class_fields = mochi.db.rows(
			"select id, name, fieldtype, flags, multi, rank, min, max, pattern, minlength, maxlength, prefix, suffix, format, card, position, rows from fields where project=? and class=? order by rank",
			project_id, c["id"]
		) or []
		if class_fields:
			fields[c["id"]] = []
			for f in class_fields:
				field = {
					"id": f["id"],
					"name": f["name"],
					"fieldtype": f["fieldtype"],
					"flags": f["flags"],
					"card": f["card"],
					"rank": f["rank"],
					"rows": f["rows"],
				}
				if f["multi"]:
					field["multi"] = f["multi"]
				if f["position"]:
					field["position"] = f["position"]
				if f["min"]:
					field["min"] = f["min"]
				if f["max"]:
					field["max"] = f["max"]
				if f["pattern"]:
					field["pattern"] = f["pattern"]
				if f["minlength"]:
					field["minlength"] = f["minlength"]
				if f["maxlength"]:
					field["maxlength"] = f["maxlength"]
				if f["prefix"]:
					field["prefix"] = f["prefix"]
				if f["suffix"]:
					field["suffix"] = f["suffix"]
				if f["format"]:
					field["format"] = f["format"]
				fields[c["id"]].append(field)

	# Read options
	options = {}
	for c in class_rows:
		class_options = {}
		for f in (fields.get(c["id"], [])):
			if f["fieldtype"] == "enumerated":
				field_options = mochi.db.rows(
					"select id, name, colour, icon, rank from options where project=? and class=? and field=? order by rank",
					project_id, c["id"], f["id"]
				) or []
				if field_options:
					opts = []
					for opt in field_options:
						o = {
							"id": opt["id"],
							"name": opt["name"],
							"colour": opt["colour"],
							"rank": opt["rank"],
						}
						if opt["icon"]:
							o["icon"] = opt["icon"]
						opts.append(o)
					class_options[f["id"]] = opts
		if class_options:
			options[c["id"]] = class_options

	# Read views
	views = []
	view_rows = mochi.db.rows("select id, name, viewtype, filter, columns, rows, sort, direction, rank, border, show from views where project=? order by rank", project_id) or []
	# Batch-fetch view classes and fields
	all_view_classes = mochi.db.rows("select vc.view as view, vc.class as class from view_classes vc join classes c on c.project=vc.project and c.id=vc.class where vc.project=? order by c.rank", project_id) or []
	vc_map = {}
	for vc in all_view_classes:
		vc_map.setdefault(vc["view"], []).append(vc["class"])
	all_view_fields = mochi.db.rows("select view, field from view_fields where project=? order by rank", project_id) or []
	vf_map = {}
	for vf in all_view_fields:
		vf_map.setdefault(vf["view"], []).append(vf["field"])
	for v in view_rows:
		view = {
			"id": v["id"],
			"name": v["name"],
			"viewtype": v["viewtype"],
		}
		if v["filter"]:
			view["filter"] = v["filter"]
		if v["columns"]:
			view["columns"] = v["columns"]
		if v["rows"]:
			view["rows"] = v["rows"]
		if v["sort"]:
			view["sort"] = v["sort"]
		if v["direction"] and v["direction"] != "asc":
			view["direction"] = v["direction"]
		if v["border"]:
			view["border"] = v["border"]
		if v["show"]:
			view["show"] = v["show"]
		vf = vf_map.get(v["id"], [])
		if vf:
			view["fields"] = ",".join(vf)
		vc = vc_map.get(v["id"], [])
		if vc:
			view["classes"] = vc
		views.append(view)

	return {
		"classes": classes,
		"fields": fields,
		"options": options,
		"hierarchy": hierarchy,
		"views": views,
	}

# Export the current project design as template JSON
def action_design_export(a):

	# Remote projects are exportable too: the subscriber's replica holds the
	# full design, and require_project applies the standard remote semantics
	# (owner enforces access at sync time; per-user databases isolate
	# subscribers).
	project_id, project = require_project(a, "design")
	if not project_id:
		return

	return {"data": design_export(project_id)}

# Replace a project's design with data; deletes run in foreign-key order.
# template_id resolves {labels.X} placeholders; literal names pass through
# unchanged. Within the caller's transaction (handle) every statement goes
# through it and the caller commits; else the replacement is its own.
def design_replace(project_id, data, lang, template_id, handle=None):
	# One transaction, so a failure between the deletes and apply_template leaves
	# the old design in place. An uncommitted handle rolls back when the thread
	# tears down.
	own = handle == None
	if own:
		handle = mochi.db.transaction()
	row_remove("view_fields", "project=?", [project_id], handle)
	row_remove("view_classes", "project=?", [project_id], handle)
	row_remove("views", "project=?", [project_id], handle)
	row_remove("options", "project=?", [project_id], handle)
	row_remove("fields", "project=?", [project_id], handle)
	row_remove("hierarchy", "project=?", [project_id], handle)
	# Objects reference classes and SQLite checks that foreign key per deleted row,
	# not at commit, so a class still holding records cannot be dropped and
	# re-created. Remove only the classes the new design drops; apply_template
	# upserts the rest.
	keep = [c["id"] for c in data.get("classes", [])] if type(data) == "dict" else []
	for row in handle.rows("select id from classes where project=?", project_id) or []:
		if row["id"] not in keep:
			row_remove("classes", "project=? and id=?", [project_id, row["id"]], handle)
	apply_template(project_id, template_id, data, lang, handle)
	if own:
		handle.commit()

# The values the single-item actions allow for a field's type, a view's type and
# a view's sort direction, which an imported design is held to as well.
FIELD_TYPES = ["text", "number", "date", "enumerated", "user", "object", "checkbox", "checklist"]
VIEW_TYPES = ["board", "list"]
DIRECTIONS = ["asc", "desc"]

# Every column of a field row, in the order design_dump, the schema's parts and
# the sync batch carry them: the class and id, then the attributes, which a
# replica reduces on the way in (field_row) to text (FIELD_TEXT) or a whole
# number (FIELD_NUMBER).
FIELD_COLUMNS = ["class", "id", "name", "fieldtype", "flags", "multi", "rank", "card", "position", "rows", "min", "max", "pattern", "minlength", "maxlength", "prefix", "suffix", "format"]
FIELD_TEXT = ["name", "fieldtype", "flags", "position", "min", "max", "pattern", "prefix", "suffix", "format"]
FIELD_NUMBER = ["multi", "rank", "card", "rows", "minlength", "maxlength"]

# The string attributes of each part of a design, which the database refuses as
# a list or a dict part-way through design_replace.
DESIGN_TEXT = {
	"classes": ["requests", "title"],
	"fields": ["flags", "position", "min", "max", "pattern", "prefix", "suffix", "format"],
	"options": ["colour", "icon"],
	"views": ["filter", "columns", "rows", "sort", "border", "fields", "show"],
}

# The columns of its own a list view may draw besides its fields (views.show),
# by the names the clients use for them.
VIEW_SHOW = ["class", "id"]

# view_show(value) -> the show list a view's show attribute holds, as stored
# (VIEW_SHOW's names, comma-separated, each once), or None for a value that is
# not one: text naming anything else.
def view_show(value):
	if value == None or value == "":
		return ""
	if type(value) != "string":
		return None
	names = [name.strip() for name in value.split(",") if name.strip()]
	for name in names:
		if name not in VIEW_SHOW:
			return None
	return ",".join([name for name in VIEW_SHOW if name in names])

# design_text(item, part) -> whether every string attribute of part that item
# carries is a string.
def design_text(item, part):
	for key in DESIGN_TEXT[part]:
		if item.get(key) != None and type(item[key]) != "string":
			return False
	return True

# design_id: is value an id the design editor could have produced? Ids are
# URL segments and members of the comma-separated view lists, so only what a
# structural id may hold is admissible (structural_valid): anything else breaks
# a route or a list.
def design_id(value):
	return structural_valid(value)

# design_integer: an absent or integer attribute. A string in an integer
# column lands by affinity or aborts the replace mid-transaction.
def design_integer(value):
	return value == None or type(value) == "int"

# A design is arbitrary user-supplied JSON, and apply_template indexes into it
# by shape - classes and views as lists, hierarchy, fields and options as dicts
# keyed by class - so the wrong shape raises part-way through the replacement.
# Returns an error key, or None when the design can be applied.
def design_invalid(data):
	if type(data) != "dict":
		return "errors.invalid_design"
	if type(data.get("classes", [])) != "list" or type(data.get("views", [])) != "list":
		return "errors.invalid_design"
	for key in ["hierarchy", "fields", "options"]:
		if type(data.get(key, {})) != "dict":
			return "errors.invalid_design"
	for c in data.get("classes", []):
		if type(c) != "dict" or not design_id(c.get("id")) or type(c.get("name")) != "string":
			return "errors.invalid_design"
		if not design_integer(c.get("rank")) or not design_text(c, "classes"):
			return "errors.invalid_design"
	for parents in data.get("hierarchy", {}).values():
		if type(parents) not in ["list", "tuple"]:
			return "errors.invalid_design"
		for parent in parents:
			if type(parent) != "string":
				return "errors.invalid_design"
	for fields in data.get("fields", {}).values():
		if type(fields) not in ["list", "tuple"]:
			return "errors.invalid_design"
		for f in fields:
			if type(f) != "dict" or not design_id(f.get("id")) or type(f.get("name")) != "string":
				return "errors.invalid_design"
			if f.get("fieldtype", "text") not in FIELD_TYPES or not design_text(f, "fields"):
				return "errors.invalid_design"
			for key in ["rank", "multi", "card", "rows", "minlength", "maxlength"]:
				if not design_integer(f.get(key)):
					return "errors.invalid_design"
	for class_options in data.get("options", {}).values():
		if type(class_options) != "dict":
			return "errors.invalid_design"
		for field_options in class_options.values():
			if type(field_options) not in ["list", "tuple"]:
				return "errors.invalid_design"
			for opt in field_options:
				if type(opt) != "dict" or not design_id(opt.get("id")) or type(opt.get("name")) != "string":
					return "errors.invalid_design"
				if not design_integer(opt.get("rank")) or not design_text(opt, "options"):
					return "errors.invalid_design"
	for v in data.get("views", []):
		if type(v) != "dict" or not design_id(v.get("id")) or type(v.get("name")) != "string":
			return "errors.invalid_design"
		if not design_integer(v.get("rank")) or not design_text(v, "views"):
			return "errors.invalid_design"
		if v.get("viewtype", "board") not in VIEW_TYPES or v.get("direction", "asc") not in DIRECTIONS:
			return "errors.invalid_design"
		if type(v.get("classes", [])) not in ["list", "tuple"]:
			return "errors.invalid_design"
		if view_show(v.get("show")) == None:
			return "errors.invalid_design"
	return None

# objects carries a foreign key to classes, so a class that still holds records
# cannot be deleted. Name the classes the incoming design drops while they are
# still in use, so the caller can refuse before writing anything.
def design_classes_missing(project_id, data):
	incoming = [c["id"] for c in data.get("classes", [])]
	missing = []
	for row in mochi.db.rows("select distinct class from objects where project=?", project_id) or []:
		if row["class"] not in incoming:
			missing.append(row["class"])
	return sorted(missing, key=lambda name: mochi.text.sortkey(name))

# Name the classes and fields a design references without defining, so the
# caller can refuse before the foreign keys fail mid-replacement. Hierarchy
# parents and view field lists are not checked: no foreign key covers them and
# an export may carry stale entries there.
def design_references_missing(data):
	classes = [c["id"] for c in data.get("classes", [])]
	fields = {}
	for cls, class_fields in data.get("fields", {}).items():
		fields[cls] = [f["id"] for f in class_fields]
	missing = []
	for cls in data.get("hierarchy", {}):
		if cls not in classes:
			missing.append("hierarchy[" + cls + "]")
	for cls in data.get("fields", {}):
		if cls not in classes:
			missing.append("fields[" + cls + "]")
	for cls, class_options in data.get("options", {}).items():
		if cls not in classes:
			missing.append("options[" + cls + "]")
			continue
		for field in class_options:
			if field not in fields.get(cls, []):
				missing.append("options[" + cls + "][" + field + "]")
	for v in data.get("views", []):
		for cls in v.get("classes", []):
			if type(cls) != "string" or cls not in classes:
				missing.append("views[" + v["id"] + "][" + str(cls) + "]")
	return sorted(missing, key=lambda name: mochi.text.sortkey(name))

def action_design_import(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		a.error.label(400, "errors.cannot_import_design_to_remote_project")
		return

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	data_str = a.input("data")
	template_id = a.input("template") or ""
	template_version = safe_int(a.input("version"))
	lang = user_language()

	if data_str and len(data_str) > 1000000:
		a.error.label(400, "errors.design_data_too_large")
		return

	if len(template_id) > 100:
		a.error.label(400, "errors.template_id_too_long")
		return

	# Load design data from JSON string or from built-in template file
	data = None
	if data_str:
		data = json.decode(data_str, None)
	elif template_id:
		templates = get_templates(lang)
		if template_id not in templates:
			a.error.label(400, "errors.invalid_template")
			return
		content = mochi.app.asset.read("templates/" + template_id + ".json")
		data = json.decode(str(content), None)
		template_version = templates[template_id]["version"]
	else:
		a.error.label(400, "errors.design_data_or_template_is_required")
		return

	# Everything that can refuse this design refuses it before the first write.
	problem = design_invalid(data)
	if problem:
		a.error.label(400, problem)
		return

	dangling = design_references_missing(data)
	if dangling:
		a.error.label(400, "errors.design_reference_unknown", references=", ".join(dangling))
		return

	missing = design_classes_missing(project_id, data)
	if missing:
		a.error.label(400, "errors.design_class_in_use", classes=", ".join(missing))
		return

	design_replace(project_id, data, lang, template_id)
	# Replicas hold the design too. Nothing else carries a wholesale change to
	# them, and the resync path is throttled to once a minute.
	broadcast_event(project_id, "design/replace", {"project": project_id, "design": design_dump(project_id)})

	# Update template tracking
	row_set("projects", "id=?", [project_id], {"template": template_id, "template_version": template_version})

	return {"data": {"success": True}}

# Collect an object's (or, with kind "comment", a comment's) attachments for
# export, each naming its archive entry and its size, which the import holds
# the entry to. One whose bytes cannot be read (a remote copy whose pull failed
# or is backing off) is not exported, and is listed in skipped, {id, name},
# for the manifest to name, rather than failing the export.
def export_attachments(object_id, project_id, frm, entries, kind="object", skipped=None):
	result = []
	for att in attachment_list(object_id, project_id, kind) or []:
		name = "files/" + att["id"]
		entry = attachment_entry(att["id"], name, frm)
		if entry == None:
			if skipped != None:
				skipped.append({"id": att["id"], "name": att["name"]})
			continue
		entries.append(entry)
		result.append({
			"name": att["name"],
			"content_type": att.get("content_type", ""),
			"caption": att.get("caption", ""),
			"description": att.get("description", ""),
			"entry": name,
			"size": att["size"],
		})
	return result

# Warm the local attachment cache for a remote project before data/export:
# pulling every attachment over P2P cannot fit one action's time budget. Runs up
# to 20 seconds and reports how many remain, and how many of those it tried it
# could not fetch (failed), which the export then leaves out; callers loop
# until none remain.
def action_data_export_warm(a):

	project_id, project = require_project(a, "view")
	if not project_id:
		return

	identifiers = []
	for row in mochi.db.rows("select id from objects where project=? order by rank, id", project_id) or []:
		for att in attachment_list(row["id"], project_id) or []:
			identifiers.append(att["id"])
		for c in mochi.db.rows("select id from comments where object=?", row["id"]) or []:
			for att in attachment_list(c["id"], project_id, "comment") or []:
				identifiers.append(att["id"])

	start = mochi.time.now()
	failed = 0
	for i, identifier in enumerate(identifiers):
		# Under the Android client's 30-second read timeout.
		if mochi.time.now() - start > 20:
			return {"data": {"attachments": len(identifiers), "remaining": len(identifiers) - i, "failed": failed}}
		if not attachment_fetch(identifier, a.user.identity.id):
			failed += 1

	return {"data": {"attachments": len(identifiers), "remaining": 0, "failed": failed}}

# Export the project's data as a format 3 archive: a manifest.json holding a
# design snapshot and the data, with each attachment's bytes as an entry beside
# it, so the file alone reproduces the project. Watchers are not included. Objects whose
# parent is missing locally are pruned with their links so the file always
# passes its own import.
def action_data_export(a):

	# Remote projects export from the subscriber's replica - the same tables
	# the board reads - so the file matches what the user sees.
	project_id, project = require_project(a, "view")
	if not project_id:
		return

	# Attachment bytes travel as archive entries rather than inside the
	# manifest: embedding them meant holding every attachment, base64-expanded
	# by a third, in memory at once, and an attachment may be as large as the
	# uploader's remaining quota.
	entries = []
	# The attachments whose bytes could not be read, named in the manifest so
	# the file says what it lacks.
	skipped = []

	# Values are filtered against the design snapshot: a field removed from
	# the design can leave orphan value rows, which the app never renders -
	# exporting them would make the file fail its own import.
	design = design_export(project_id)
	declared = {}
	for class_id, class_fields in design["fields"].items():
		for f in class_fields:
			declared[class_id + "/" + f["id"]] = True

	rows = mochi.db.rows("select id, class, number, parent, created, updated from objects where project=? order by rank, created desc, id desc", project_id) or []

	# Prune orphans: an object whose parent has no local row is unreachable in
	# the app and would fail the file's own import validation. Repeat so a
	# chain of orphans prunes fully; each pass removes at least one or stops.
	present = {}
	for row in rows:
		present[row["id"]] = True
	for _ in rows:
		changed = False
		for row in rows:
			if row["id"] in present and row["parent"] and row["parent"] not in present:
				present.pop(row["id"])
				changed = True
		if not changed:
			break

	objects = []
	for row in rows:
		if row["id"] not in present:
			continue
		object = {
			"id": row["id"],
			"class": row["class"],
			"number": row["number"],
			"created": row["created"],
			"updated": row["updated"],
		}
		if row["parent"]:
			object["parent"] = row["parent"]
		values = {}
		for v in mochi.db.rows("select field, value from \"values\" where object=?", row["id"]) or []:
			if v["value"] != "" and (row["class"] + "/" + v["field"]) in declared:
				values[v["field"]] = v["value"]
		if values:
			object["values"] = values
		comments = []
		for c in mochi.db.rows("select id, parent, author, name, content, created, edited from comments where object=? order by created, id", row["id"]) or []:
			comment = {
				"id": c["id"],
				"author": c["author"],
				"name": c["name"],
				"content": c["content"],
				"created": c["created"],
			}
			if c["parent"]:
				comment["parent"] = c["parent"]
			if c["edited"]:
				comment["edited"] = c["edited"]
			attachments = export_attachments(c["id"], project_id, a.user.identity.id, entries, "comment", skipped)
			if attachments:
				comment["attachments"] = attachments
			comments.append(comment)
		if comments:
			object["comments"] = comments
		attachments = export_attachments(row["id"], project_id, a.user.identity.id, entries, "object", skipped)
		if attachments:
			object["attachments"] = attachments
		activity = []
		for act in mochi.db.rows("select user, action, field, oldvalue, newvalue, created from activity where object=? order by created, id", row["id"]) or []:
			activity.append({
				"user": act["user"],
				"action": act["action"],
				"field": act["field"],
				"oldvalue": act["oldvalue"],
				"newvalue": act["newvalue"],
				"created": act["created"],
			})
		if activity:
			object["activity"] = activity
		requests = []
		for r in mochi.db.rows("select type, repository, name, source, target, status, title, description, draft, created, updated from requests where object=? order by created, id", row["id"]) or []:
			requests.append({
				"type": r["type"],
				"repository": r["repository"],
				"name": r["name"],
				"source": r["source"],
				"target": r["target"],
				"status": r["status"],
				"title": r["title"],
				"description": r["description"],
				"draft": r["draft"],
				"created": r["created"],
				"updated": r["updated"],
			})
		if requests:
			object["requests"] = requests
		objects.append(object)

	links = []
	for l in mochi.db.rows("select source, target, linktype, created from links where project=? order by created, source, target", project_id) or []:
		if l["source"] not in present or l["target"] not in present:
			continue
		links.append({
			"source": l["source"],
			"target": l["target"],
			"linktype": l["linktype"],
			"created": l["created"],
		})

	result = {
		"format": 3,
		"project": {"name": project["name"], "description": project["description"], "prefix": project["prefix"]},
		"design": design,
		"objects": objects,
	}
	if links:
		result["links"] = links
	if skipped:
		result["skipped"] = skipped

	# Built in cache and deleted once served: an export is a download, not stored
	# state, and cache resolves for the requesting user where file storage reads as
	# the entity owner, so a subscriber exporting another's crm writes and reads
	# the same place.
	archive = "exports/" + mochi.uid() + ".zip"
	entries.append({"name": "manifest.json", "data": json.encode(result)})
	mochi.archive.write(archive, entries, cache=True)
	a.write.cache(archive, content_type="application/zip")
	mochi.cache.delete(archive)

# The most an import reads into memory - a format 2 upload, or a format 3
# archive's manifest - checked against the file's or the entry's own size
# before it is read. Far above any real export's manifest, and core's own
# ceiling on mochi.archive.read (64 MiB), past which the read itself fails.
IMPORT_MAXIMUM = 67108864

# Validate and decode a container's attachment list in place for an import:
# each entry must be a dict with a name and base64 data, and "data" is
# replaced with the decoded bytes so the write phase never re-decodes.
# Returns False on any invalid entry.
def import_attachments_decode(container):
	attachments = container.get("attachments") or []
	if type(attachments) != "list":
		return False
	for att in attachments:
		if type(att) != "dict" or not att.get("name"):
			return False
		# Format 3 names an entry in the archive; the bytes go straight from
		# there to their resting place and are never a value here, held to the
		# size the export recorded beside it. Format 2 carried them
		# base64-encoded inline, and still imports.
		if type(att.get("entry")) == "string":
			size = att.get("size")
			if size != None and (type(size) != "int" or size < 0):
				return False
			continue
		if type(att.get("data")) != "string":
			return False
		data = mochi.decode.base64(att["data"])
		if data == None:
			return False
		att["data"] = data
	return True

# Remove staged archives an earlier import abandoned: Starlark has no finally,
# so a later import collects rather than each exit deleting. Anything over an
# hour old has no writer - no handler outlives the Starlark time limit.
def import_staging_sweep():
	if not mochi.file.exists("imports"):
		return
	for entry in mochi.file.list("imports") or []:
		name = entry.get("name", "") if type(entry) == "dict" else entry
		if not name:
			continue
		age = mochi.file.age("imports/" + name)
		if age != None and age > 3600:
			mochi.file.delete("imports/" + name)

# import_attachment_stage(archive, att, sizes) -> the file of one imported
# attachment, put down with no row (attachment_unpack, attachment_stage), or
# None when it cannot be. Format 3 streams from the archive, held to the size
# the manifest records for the entry, or, in a file from before the manifest
# recorded one, to the size the archive's own listing gives it (sizes, entry ->
# size): an entry cut short, or absent, fails rather than landing as a
# whole-looking attachment. Format 2 has the bytes in hand.
def import_attachment_stage(archive, att, sizes):
	if type(att.get("entry")) == "string":
		if not archive:
			return None
		size = att.get("size")
		if size == None:
			size = sizes.get(att["entry"])
			if size == None:
				return None
		return attachment_unpack(archive, att["entry"], att["name"], att.get("content_type") or "", size)
	if att.get("data") != None:
		return attachment_stage(att["name"], att["data"], att.get("content_type") or "")
	return None

# storage_remaining() -> the bytes left to the account to store. Development
# value "storage/remaining" sets it, so a flow holds an import to a quota no
# account here is near.
def storage_remaining():
	remaining = development("storage/remaining", -1)
	if remaining >= 0:
		return remaining
	return mochi.file.remaining()

# import_attachment_size(att, sizes) -> the bytes one imported attachment's file
# takes: the size the manifest records for its archive entry, or the archive's
# own listing gives it (sizes), or a format 2 file's decoded bytes.
def import_attachment_size(att, sizes):
	if type(att.get("entry")) == "string":
		size = att.get("size")
		if size == None:
			size = sizes.get(att["entry"])
		return size if type(size) == "int" and size > 0 else 0
	if att.get("data") != None:
		return len(att["data"])
	return 0

# import_discard(archive, staged): an import that stops leaves nothing behind -
# the uploaded archive, and every attachment file it had put down (staged, the
# dicts import_attachment_stage answered), none of which any row names.
def import_discard(archive, staged):
	for file in staged:
		mochi.file.delete(attachment_filename(file["id"], file["name"]))
	if archive:
		mochi.file.delete(archive)

# import_cycle(parents) -> whether the parent links of a file's objects (id ->
# parent id) loop: an object its own parent, or two or more naming each other.
# Each object is walked once, so a long chain costs no more than its length.
def import_cycle(parents):
	done = {}
	for start in parents:
		if start in done:
			continue
		path = {}
		current = start
		for _ in range(len(parents) + 1):
			if current in path:
				return True
			if current in done or current not in parents:
				break
			path[current] = True
			current = parents[current]
		for key in path:
			done[key] = True
	return False

# import_text(value) -> whether value may stand for a text column: absent, or a
# string.
def import_text(value):
	return value == None or type(value) == "string"

# import_author(value, importer) -> the author an imported comment is given:
# its own when a well-formed identity id, since that decides who may edit or
# delete it, else the importer's. The name beside it is display-only.
def import_author(value, importer):
	return value if type(value) == "string" and mochi.text.valid(value, "entity") else importer

def import_design(project_id, design):
	"""Membership maps an import is validated against, keyed "class",
	"class/field" and "class/parent": from the file's design when the import
	applies one, else from the current tables."""
	classes = {}
	fields = {}
	hierarchy = {}
	if design != None:
		for c in design.get("classes", []):
			classes[c["id"]] = True
		for cls, members in design.get("fields", {}).items():
			for f in members:
				fields[cls + "/" + f["id"]] = True
		for cls, parents in design.get("hierarchy", {}).items():
			for parent in parents:
				if type(parent) == "string":
					hierarchy[cls + "/" + parent] = True
		return classes, fields, hierarchy
	for c in mochi.db.rows("select id from classes where project=?", project_id) or []:
		classes[c["id"]] = True
	for f in mochi.db.rows("select class, id from fields where project=?", project_id) or []:
		fields[f["class"] + "/" + f["id"]] = True
	for h in mochi.db.rows("select class, parent from hierarchy where project=?", project_id) or []:
		hierarchy[h["class"] + "/" + h["parent"]] = True
	return classes, fields, hierarchy

# Import a data/export snapshot. Objects and comments get fresh ids with in-file
# references remapped, so importing twice creates two copies; file numbers are
# kept only into an empty project. Asked to (the design input), the import
# applies the file's own design first, in the same transaction, and validates
# against it; otherwise the project's design must already hold every class and
# field the file names, and the file's design is not read.
def action_data_import(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		a.error.label(400, "errors.cannot_import_data_to_remote_project")
		return

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	# An upload streams to disk rather than becoming a value: a format 3
	# archive carries the attachment bytes, and reading those into memory to
	# find the manifest would undo what the container is for. A format 2 file
	# is JSON all through and is read as before. Either is bounded before it is
	# read (IMPORT_MAXIMUM): checked after, it would already be in memory.
	archive = ""
	sizes = {}
	maximum = development("imports/maximum", IMPORT_MAXIMUM)
	data_string = a.input("data")
	if not data_string and a.files("file"):
		import_staging_sweep()
		upload = "imports/" + mochi.uid()
		a.upload("file", upload)
		listing = mochi.archive.list(upload)
		if listing != None:
			archive = upload
			# Each entry's size as the archive lists it, the first of a name,
			# which is the one mochi.archive.read and extract take.
			for entry in listing:
				if entry["name"] not in sizes:
					sizes[entry["name"]] = entry["size"]
			if sizes.get("manifest.json", 0) > maximum:
				import_discard(archive, [])
				a.error.label(400, "errors.data_too_large")
				return
			data_string = str(mochi.archive.read(upload, "manifest.json") or "")
		else:
			content = mochi.file.read(upload, maximum=maximum)
			mochi.file.delete(upload)
			if content == None:
				a.error.label(400, "errors.data_too_large")
				return
			data_string = str(content)
	if not data_string:
		import_discard(archive, [])
		a.error.label(400, "errors.data_is_required")
		return
	if len(data_string) > maximum:
		import_discard(archive, [])
		a.error.label(400, "errors.data_too_large")
		return
	data = json.decode(data_string, None)
	if type(data) != "dict":
		import_discard(archive, [])
		a.error.label(400, "errors.invalid_data")
		return

	# The attachment files the import has put down, which a refusal deletes
	# with the archive (import_discard).
	staged = []

	# refuse(status, key, **arguments): answer a refusal of the import, leaving
	# nothing it put down behind.
	def refuse(status, key, **arguments):
		import_discard(archive, staged)
		a.error.label(status, key, **arguments)

	# A container carries the design its objects were validated against; applying
	# it here restores a backup in one upload (the client cannot parse
	# archive-entry attachments to sequence it itself).
	design = None
	if a.input("design") and type(data.get("design")) == "dict":
		problem = design_invalid(data["design"])
		if problem:
			refuse(400, problem)
			return
		dangling = design_references_missing(data["design"])
		if dangling:
			refuse(400, "errors.design_reference_unknown", references=", ".join(dangling))
			return
		missing = design_classes_missing(project_id, data["design"])
		if missing:
			refuse(400, "errors.design_class_in_use", classes=", ".join(missing))
			return
		design = data["design"]

	objects = data.get("objects") or []
	links = data.get("links") or []
	if type(objects) != "list" or type(links) != "list":
		refuse(400, "errors.invalid_data")
		return
	if not objects and not links:
		refuse(400, "errors.nothing_to_import")
		return

	# The design the objects are validated against: the file's own when it is
	# being applied, else the current one. Nothing is written until the whole
	# file has passed, so a refused import leaves the design as it was.
	classes, fields, hierarchy = import_design(project_id, design)

	# File-local object ids, for remapping and parent class lookups, and the
	# parent each names. The text a row binds is a string or absent, so no
	# statement meets a value it cannot bind part-way through the write.
	imported = {}
	parents = {}
	for o in objects:
		if type(o) != "dict" or type(o.get("id")) != "string" or not o["id"] or type(o.get("class")) != "string" or not o["class"] or not import_text(o.get("parent")):
			refuse(400, "errors.invalid_data")
			return
		imported[o["id"]] = o["class"]
		parents[o["id"]] = o.get("parent") or ""

	# An object that is its own parent, or objects that name each other, would
	# sit in no tree, and deleting one would walk the loop.
	if import_cycle(parents):
		refuse(400, "errors.cannot_set_parent_would_create_a_cycle")
		return

	# Validate everything before writing anything
	for o in objects:
		if o["class"] not in classes:
			refuse(400, "errors.unknown_class", name=o["class"])
			return
		parent = o.get("parent") or ""
		parent_class = ""
		if parent:
			if parent in imported:
				parent_class = imported[parent]
			else:
				row = mochi.db.row("select class from objects where id=? and project=?", parent, project_id)
				if not row:
					refuse(404, "errors.parent_object_not_found")
					return
				parent_class = row["class"]
		if (o["class"] + "/" + parent_class) not in hierarchy:
			refuse(400, "errors.hierarchy_disallowed")
			return
		values = o.get("values") or {}
		if type(values) != "dict":
			refuse(400, "errors.invalid_data")
			return
		comments = o.get("comments") or []
		if type(comments) != "list":
			refuse(400, "errors.invalid_data")
			return
		# A comment's parent is a comment earlier in the same object's list, so a
		# thread can hold no loop.
		earlier = {}
		for c in comments:
			if type(c) != "dict" or not c.get("content"):
				refuse(400, "errors.invalid_data")
				return
			if not import_text(c.get("id")) or not import_text(c.get("parent")) or not import_text(c.get("name")):
				refuse(400, "errors.invalid_data")
				return
			if c.get("parent") and c["parent"] not in earlier:
				refuse(400, "errors.parent_comment_not_found")
				return
			if c.get("id"):
				earlier[c["id"]] = True
			if not import_attachments_decode(c):
				refuse(400, "errors.invalid_data")
				return
		if not import_attachments_decode(o):
			refuse(400, "errors.invalid_data")
			return
		activity = o.get("activity") or []
		if type(activity) != "list":
			refuse(400, "errors.invalid_data")
			return
		for act in activity:
			if type(act) != "dict" or not act.get("action") or not import_text(act.get("user")):
				refuse(400, "errors.invalid_data")
				return
		requests = o.get("requests") or []
		if type(requests) != "list":
			refuse(400, "errors.invalid_data")
			return
		for r in requests:
			if type(r) != "dict":
				refuse(400, "errors.invalid_data")
				return
	for l in links:
		if type(l) != "dict" or type(l.get("source")) != "string" or not l["source"] or type(l.get("target")) != "string" or not l["target"] or not l.get("linktype"):
			refuse(400, "errors.invalid_data")
			return
		for end in [l["source"], l["target"]]:
			if end not in imported and not mochi.db.exists("select 1 from objects where id=? and project=?", end, project_id):
				refuse(400, "errors.invalid_link")
				return

	# The attachments' files, against the storage left to the account they go
	# to: a store the quota refuses part-way would end the handler.
	needed = 0
	for o in objects:
		for container in [o] + (o.get("comments") or []):
			for att in container.get("attachments") or []:
				needed += import_attachment_size(att, sizes)
	if needed > storage_remaining():
		refuse(413, "errors.import_storage_full")
		return

	# Every attachment's file goes down before any row is written: one an entry
	# cannot fill (absent, or not the size the file records) refuses the import
	# having written no row, and the files go with the refusal. A store that
	# fails outright ends the handler with no row written either; the files it
	# had put down are the orphan sweep's (attachment_sweep), since no row names
	# them.
	for o in objects:
		for container in [o] + (o.get("comments") or []):
			for att in container.get("attachments") or []:
				file = import_attachment_stage(archive, att, sizes)
				if file == None:
					if type(att.get("entry")) == "string":
						refuse(400, "errors.import_attachment_damaged", name=attachment_name(att["name"]))
					else:
						refuse(400, "errors.data_too_large")
					return
				staged.append(file)
				att["staged"] = file

	now = mochi.time.now()

	# Fresh ids for every imported object, assigned up front so forward
	# references (a parent later in the file) remap correctly
	remap = {}
	for o in objects:
		remap[o["id"]] = mochi.uid()

	# The design replacement and every row of the file go in one transaction,
	# committed once the last is written: a refusal part-way, or an abort, leaves
	# the project as it was, its old design and none of the file's rows. It
	# holds the write lock from its start, so a move or a create during the
	# import cannot mint a key or take a number the import also writes.
	handle = mochi.db.transaction()
	counts = import_write(handle, project_id, design, user_language(), objects, links, remap, fields, a.user.identity.id, a.user.identity.name, now)
	if counts == None:
		handle.rollback()
		refuse(400, "errors.invalid_data")
		return
	handle.commit()

	if archive:
		mochi.file.delete(archive)

	# Replicas hold the design too: a design/replace prunes what the new one
	# dropped, as action_design_import's does.
	if design != None:
		broadcast_event(project_id, "design/replace", {"project": project_id, "design": design_dump(project_id)})

	# A full snapshot, built once, to every member who may still see the project
	# (recipients), never to the owner's own identity, which mochi.message.send
	# would deliver back here. event_sync_batch applies it idempotently, so it
	# replaces per-record broadcasts for bulk changes.
	allowed, _ = recipients(project_id)
	if allowed:
		chunks = project_batch(project_id)
		for s in allowed:
			batch_send(project_id, s["id"], chunks)

	return {"data": {"objects": len(objects), "comments": counts["comments"], "attachments": counts["attachments"], "links": len(links)}}

# import_write(handle, project_id, design, language, objects, links, remap,
# fields, user, name, now) -> {comments, attachments}, the counts written, or
# None when a row was refused: writes a validated import through handle - the
# design when one is applied, then every object, value, comment, attachment
# row (each file put down already, att["staged"]), activity entry, request and
# link. The objects append below the project-wide maximum key, in file order
# (see rank_after_all), and number on from the project's highest, not a shared
# counter. Every read that must see the import's writes goes through handle.
def import_write(handle, project_id, design, language, objects, links, remap, fields, user, name, now):
	if design != None:
		design_replace(project_id, design, language, "", handle)

	if objects:
		row = handle.row("select max(rank) as r from objects where project=?", project_id)
		previous = row["r"] if (row and row["r"]) else None
		number = handle.row("select coalesce(max(number), 0) as n from objects where project=?", project_id)["n"]

		# Preserve the file's object numbers when importing into an empty
		# project, keeping cross-references like "#42" in comment text valid. A
		# project that already has objects assigns fresh numbers to avoid
		# collisions, as does a file whose numbers are missing or not unique.
		preserve = number == 0
		if preserve:
			seen = {}
			for o in objects:
				n = safe_int(o.get("number"))
				if n < 1 or n in seen:
					preserve = False
					break
				seen[n] = True

		for o in objects:
			parent = o.get("parent") or ""
			previous = rank_between(previous, None)
			if preserve:
				object_number = safe_int(o.get("number"))
			else:
				number += 1
				object_number = number
			created = safe_int(o.get("created")) or now
			updated = safe_int(o.get("updated")) or now
			if not row_merge("objects", ["id"], {"id": remap[o["id"]], "project": project_id, "class": o["class"], "number": object_number, "parent": remap.get(parent, parent), "rank": previous, "created": created, "updated": updated}, handle):
				return None

	comments = 0
	attachments = 0
	for o in objects:
		object_id = remap[o["id"]]
		# Values for fields the design doesn't declare are skipped, not
		# rejected: older exports can carry orphan values from fields that
		# were later removed from the design, and the app never renders them.
		# A value its field cannot hold, by the rule the value actions apply
		# (validate_field_value, read through handle, which holds the design
		# just applied), is dropped the same way: an option since removed or a
		# number past a limit set later would otherwise stop a backup restoring.
		for field, value in (o.get("values") or {}).items():
			if type(value) in ("int", "float"):
				value = str(value)
			if type(value) != "string" or value == "" or (o["class"] + "/" + field) not in fields:
				continue
			if check_length(value, 50000) or validate_field_value(project_id, o["class"], field, value, handle) != None:
				continue
			if not row_merge("values", ["object", "field"], {"object": object_id, "field": field, "value": value}, handle):
				return None
		file_comments = o.get("comments") or []
		comment_ids = []
		comment_remap = {}
		for c in file_comments:
			comment_id = mochi.uid()
			comment_ids.append(comment_id)
			# A parent names the first comment holding its id, which validation
			# found earlier in the list.
			if c.get("id") and c["id"] not in comment_remap:
				comment_remap[c["id"]] = comment_id
		for i, c in enumerate(file_comments):
			comment_parent = comment_remap.get(c.get("parent") or "", "")
			if not row_merge("comments", ["id"], {"id": comment_ids[i], "object": object_id, "parent": comment_parent, "author": import_author(c.get("author"), user), "name": c.get("name") or name, "content": str(c["content"]), "created": safe_int(c.get("created")) or now, "edited": safe_int(c.get("edited"))}, handle):
				return None
			comments += 1
			for att in (c.get("attachments") or []):
				attachment_insert(handle, comment_ids[i], att["staged"], att.get("caption") or "", att.get("description") or "", "comment")
				attachments += 1
		for att in (o.get("attachments") or []):
			attachment_insert(handle, object_id, att["staged"], att.get("caption") or "", att.get("description") or "", "object")
			attachments += 1
		file_activity = o.get("activity") or []
		if file_activity:
			for act in file_activity:
				handle.execute(
					"insert into activity (id, object, user, action, field, oldvalue, newvalue, created) values (?, ?, ?, ?, ?, ?, ?, ?)",
					mochi.uid(), object_id, act.get("user") or user, str(act["action"]), str(act.get("field") or ""), str(act.get("oldvalue") or ""), str(act.get("newvalue") or ""), safe_int(act.get("created")) or now
				)
		else:
			handle.execute(
				"insert into activity (id, object, user, action, field, oldvalue, newvalue, created) values (?, ?, ?, 'created', '', '', '', ?)",
				mochi.uid(), object_id, user, now
			)
		for r in (o.get("requests") or []):
			if not row_merge("requests", ["id"], {"id": mochi.uid(), "object": object_id, "type": str(r.get("type") or ""), "repository": str(r.get("repository") or ""), "source": str(r.get("source") or ""), "target": str(r.get("target") or ""), "status": str(r.get("status") or "open"), "title": str(r.get("title") or ""), "description": str(r.get("description") or ""), "draft": safe_int(r.get("draft")), "created": safe_int(r.get("created")) or now, "updated": safe_int(r.get("updated")) or now, "name": request_name(r.get("name"))}, handle):
				return None

	# Both ends in this project, read through the handle, which holds the
	# objects just written: links are keyed without the project, so a foreign
	# end would overwrite another project's link.
	for l in links:
		source = remap.get(l["source"], l["source"])
		target = remap.get(l["target"], l["target"])
		if not handle.exists("select 1 from objects where id=? and project=?", source, project_id) or not handle.exists("select 1 from objects where id=? and project=?", target, project_id):
			continue
		if not row_merge("links", ["source", "target", "linktype"], {"project": project_id, "source": source, "target": target, "linktype": str(l["linktype"]), "created": safe_int(l.get("created")) or now}, handle):
			return None

	row_set("projects", "id=?", [project_id], {"updated": now}, handle)
	return {"comments": comments, "attachments": attachments}

# ============================================================================
# Project Actions
# ============================================================================

# List available templates
def action_templates(a):
	return {"data": {"templates": list(get_templates(user_language()).values())}}

# List user's projects
def action_project_list(a):

	# The owner's name is their row in the roster, which a replica holds too,
	# found by the owner's identity (project_owner_name).
	rows = mochi.db.rows("""select p.id, p.name, p.description, p.prefix, p.owner, p.server, p.created, p.updated,
		coalesce((select s.name from subscribers s where s.project=p.id and s.id=p.identity), case when p.owner=1 then (select s.name from subscribers s where s.project=p.id order by s.subscribed asc limit 1) end) as ownername
		from projects p order by p.updated desc""")
	projects = []
	for row in rows or []:
		projects.append({
			"id": row["id"],
			"fingerprint": mochi.entity.fingerprint(row["id"]),
			"name": row["name"],
			"description": row["description"],
			"prefix": row["prefix"],
			"owner": {"local": row["owner"] == 1, "name": row["ownername"] or ""},
			"server": row["server"],
			"created": row["created"],
			"updated": row["updated"],
		})
	return {"data": {"projects": projects}}

# Create a new project
def action_project_create(a):

	name = a.input("name")
	if not name or not mochi.text.valid(name, "name"):
		a.error.label(400, "errors.invalid_name")
		return

	template = a.input("template")
	if not template:
		a.error.label(400, "errors.template_is_required")
		return

	lang = user_language()
	templates = get_templates(lang)
	if template not in templates:
		a.error.label(400, "errors.invalid_template")
		return

	tmpl_version = templates[template]["version"]
	description = a.input("description") or ""
	prefix = a.input("prefix") or "PROJ"
	# privacy decides whether the directory lists the project and nothing else;
	# readable whether anyone may view it.
	privacy = a.input("privacy") or "private"
	if privacy not in ("public", "private"):
		a.error.label(400, "errors.invalid_data")
		return
	readable = a.input("readable")
	if readable == None:
		# A client that predates readable sends none, and by public it meant
		# anyone may view. Drop this once clients that send readable have
		# shipped, leaving a missing readable members-only.
		readable = "true" if privacy == "public" else "false"
	readable = readable or "false"
	if readable not in ("true", "false"):
		a.error.label(400, "errors.invalid_data")
		return

	if check_length(description, 10000):
		a.error.label(400, "errors.description_too_long")
		return
	# A prefix the request names follows the clients' rule; with none the
	# project takes the server's default.
	if a.input("prefix"):
		refusal = prefix_refusal(prefix)
		if refusal:
			a.error.label(400, refusal)
			return

	# Create Mochi entity
	entity = mochi.entity.create("project", name, privacy, description)
	if not entity:
		a.error.label(500, "errors.failed_to_create_project_entity")
		return

	now = mochi.time.now()
	creator = a.user.identity.id

	# Insert project record
	fp = mochi.entity.fingerprint(entity) or ""
	row_merge("projects", ["id"], {"id": entity, "name": name, "description": description, "prefix": prefix, "owner": 1, "identity": creator, "server": "", "fingerprint": fp, "template": template, "template_version": tmpl_version, "created": now, "updated": now})

	# Add creator as subscriber
	row_merge("subscribers", ["project", "id"], {"project": entity, "id": creator, "name": a.user.identity.name, "subscribed": now})

	# Apply template (blank template creates nothing)
	if template != "blank":
		apply_template(entity, template, None, lang)

	# Set up access control: anyone may view a readable project and nothing
	# more; the owner grants anything else on the Access tab.
	resource = "project/" + entity
	if readable == "true":
		access_ceiling("*", resource, "view", creator)
	else:
		mochi.access.deny("*", resource, "view", creator)
		mochi.access.deny("+", resource, "view", creator)
	mochi.access.allow(creator, resource, "*", creator)

	return {"data": {"id": entity, "fingerprint": mochi.entity.fingerprint(entity)}}

# Get project details
def action_project_get(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	row = mochi.db.row("select id, name, description, prefix, owner, server, template, template_version, created, updated, populated, access, checked from projects where id=?", project_id)
	if not row:
		a.error.label(404, "errors.project_not_found")
		return

	# Re-establish with the owner if this subscription has gone idle.
	maybe_resubscribe(a, project_id)

	# Get classes
	classes = mochi.db.rows("select id, name, rank, requests, title from classes where project=? order by rank", project_id) or []

	# Get all fields in one query, group by class
	fields = {}
	all_fields = mochi.db.rows("select " + ", ".join(FIELD_COLUMNS) + " from fields where project=? order by class, rank", project_id) or []
	for f in all_fields:
		fields.setdefault(f["class"], []).append(f)

	# Get all options in one query, group by class and field
	options = {}
	all_options = mochi.db.rows("select class, field, id, name, colour, icon, rank from options where project=? order by class, field, rank", project_id) or []
	for o in all_options:
		options.setdefault(o["class"], {}).setdefault(o["field"], []).append(o)

	# Get views
	views = mochi.db.rows("select id, name, viewtype, filter, columns, rows, sort, direction, rank, border, show from views where project=? order by rank, id", project_id) or []

	# Batch-fetch view classes and fields
	all_view_classes = mochi.db.rows("select vc.view as view, vc.class as class from view_classes vc join classes c on c.project=vc.project and c.id=vc.class where vc.project=? order by c.rank", project_id) or []
	vc_map = {}
	for vc in all_view_classes:
		vc_map.setdefault(vc["view"], []).append(vc["class"])
	all_view_fields = mochi.db.rows("select view, field from view_fields where project=? order by rank", project_id) or []
	vf_map = {}
	for vf in all_view_fields:
		vf_map.setdefault(vf["view"], []).append(vf["field"])
	for v in views:
		v["classes"] = vc_map.get(v["id"], [])
		v["fields"] = ",".join(vf_map.get(v["id"], []))

	# Get all hierarchy in one query, group by class
	hierarchy = {}
	all_hierarchy = mochi.db.rows("select class, parent from hierarchy where project=?", project_id) or []
	for h in all_hierarchy:
		hierarchy.setdefault(h["class"], []).append(h["parent"])

	# Determine access level
	if row["owner"] == 1:
		resource = "project/" + project_id
		if mochi.access.check(a.user.identity.id, resource, "*"):
			access = "owner"
		elif check_project_access(a.user.identity.id, project_id, "design"):
			access = "design"
		elif check_project_access(a.user.identity.id, project_id, "write"):
			access = "write"
		elif check_project_access(a.user.identity.id, project_id, "comment"):
			access = "comment"
		elif check_project_access(a.user.identity.id, project_id, "view"):
			access = "view"
		else:
			a.error.label(403, "errors.access_denied")
			return
	elif row["access"]:
		# The level the owner last confirmed answers at once, and the owner is
		# asked again after answering (schedule_access), at most once per
		# access_interval: stamped first, and only by the view that moves the
		# stamp, so views arriving together - or a page reloading every few
		# seconds while it fills - schedule one. The level only decides which
		# controls show: every write goes to the owner, which checks it, and a
		# revoke purges the replica (access/revoke). It also keeps the replica
		# readable while the owner is unreachable. A level that moves reaches a
		# page already listening as project/update; one opened after the frame shows
		# it on its next load.
		access = row["access"]
		now = mochi.time.now()
		if now - row["checked"] >= access_interval and mochi.db.execute("update projects set checked=? where id=? and checked=?", now, project_id, row["checked"]) > 0:
			mochi.schedule.after("schedule_access", {"project": project_id}, 0)
	else:
		access, response = access_ask(project_id, row)
		if access == None:
			# The owner's own status code is not passed on: a hostile one could
			# answer 401 and sign the reader out.
			remote_error(a, response if response and response.get("transport") else None)
			return
		if not access:
			a.error.label(403, "errors.access_denied")
			return

	return {"data": {
		"project": {
			"id": row["id"],
			"fingerprint": mochi.entity.fingerprint(row["id"]),
			"name": row["name"],
			"description": row["description"],
			"prefix": row["prefix"],
			"owner": {"local": row["owner"] == 1, "name": project_owner_name(project_id)},
			"server": row["server"],
			"template": {"id": row["template"], "version": row["template_version"]},
			"created": row["created"],
			"updated": row["updated"],
			"populated": row["populated"],
			"access": access,
		},
		"classes": classes,
		"fields": fields,
		"options": options,
		"views": views,
		"hierarchy": hierarchy,
	}}

# Update project
def action_project_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	row = mochi.db.row("select id, owner from projects where id=?", project_id)
	if not row:
		a.error.label(404, "errors.project_not_found")
		return

	if row["owner"] != 1:
		a.error.label(403, "errors.cannot_update_remote_project")
		return

	if not mochi.access.check(a.user.identity.id, "project/" + project_id, "*"):
		a.error.label(403, "errors.access_denied")
		return

	name = a.input("name")
	description = a.input("description")
	prefix = a.input("prefix")

	# Every input is judged before the first write, so a refused request
	# changes nothing that subscribers are not told of.
	if name and not mochi.text.valid(name, "name"):
		a.error.label(400, "errors.invalid_name")
		return
	if check_length(description, 10000):
		a.error.label(400, "errors.description_too_long")
		return
	# A prefix is judged only when it changes: one a project already has,
	# the server's old default PROJ among them, is kept as it is.
	stored = mochi.db.row("select prefix from projects where id=?", project_id)
	if prefix and prefix != stored["prefix"]:
		refusal = prefix_refusal(prefix)
		if refusal:
			a.error.label(400, refusal)
			return

	now = mochi.time.now()
	update = {"project": project_id}
	changes = {}
	if name:
		changes["name"] = name
	if description != None:
		changes["description"] = description
	if prefix:
		changes["prefix"] = prefix
	if changes:
		update.update(changes)
		changes["updated"] = now
		row_set("projects", "id=?", [project_id], changes)
	if name:
		mochi.entity.update(project_id, name=name)
	if description != None:
		mochi.entity.update(project_id, data=description)
	broadcast_event(project_id, "project/update", update)

	return {"data": {"success": True}}

# prefix_refusal(prefix) -> the label refusing a new or changed project prefix,
# or None: lowercase letters, digits and hyphens, at most 20, as the clients
# make one. The prefix is part of every readable object id.
def prefix_refusal(prefix):
	if len(prefix) > 20:
		return "errors.prefix_too_long"
	for character in prefix.elems():
		if character not in "abcdefghijklmnopqrstuvwxyz0123456789-":
			return "errors.invalid_prefix"
	return None

# Force a fresh schema pull from the owner on demand; handlers self-heal via
# request_resync only on the next bad event.
def action_project_resync(a):
	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return
	row = mochi.db.row("select id, owner from projects where id=?", project_id)
	if not row:
		a.error.label(404, "errors.project_not_found")
		return
	if row["owner"] != 0:
		# Owners are the canonical source; nothing to resync from.
		return {"data": {"synced": False}}
	# An explicit user request starts at once, whatever pull is under way or
	# ran in the last minute. Answered after the first part, as a subscribe is:
	# each further part may take 30 seconds to arrive, past what a client
	# waits. A continuation takes the rest, and synced says whether the first
	# was the last.
	synced = request_resync(project_id, False, 0, True)
	return {"data": {"synced": synced}}

# Delete project
def action_project_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	row = mochi.db.row("select id, owner from projects where id=?", project_id)
	if not row:
		a.error.label(404, "errors.project_not_found")
		return

	if row["owner"] != 1:
		a.error.label(403, "errors.cannot_delete_remote_project")
		return

	if not mochi.access.check(a.user.identity.id, "project/" + project_id, "*"):
		a.error.label(403, "errors.access_denied")
		return

	# Attachment cleanup lives in purge_project, so every teardown path gets it.
	# Notify subscribers that project is being deleted (before purging the
	# subscriber list). Send from the project entity so receivers can verify
	# the sender, matching broadcast_event and the verify_subscription check.
	# Core's replay record of each goes with the rows, as when one leaves
	# (subscriber_remove).
	subscribers = mochi.db.rows("select id from subscribers where project=?", project_id) or []
	for sub in subscribers:
		mochi.message.send(p2p_headers(project_id, sub["id"], "deleted"), {"project": project_id})
		mochi.broadcast.subscriber.remove(project_id, sub["id"])

	purge_project(project_id)
	# The project's access rules go with it: nothing else removes them.
	mochi.access.clear.resource("project/" + project_id)
	# Delete entity
	mochi.entity.delete(project_id)

	return {"data": {"success": True}}

# List project members (subscribers + unique owners + current user)
def action_people_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	# Collect unique people with names
	people = {}

	# Always include current user first so they can assign to themselves
	people[a.user.identity.id] = {"id": a.user.identity.id, "name": a.user.identity.name}

	# Add subscribers (already have names stored)
	subscribers = mochi.db.rows("select id, name from subscribers where project=?", project_id) or []
	for sub in subscribers:
		if sub["id"] not in people:
			people[sub["id"]] = {"id": sub["id"], "name": sub["name"] or person_name(sub["id"], project_id)}

	# Everyone a user field of an object names, whatever the field is called
	values = mochi.db.rows(
		"select distinct v.value as value from \"values\" v join objects o on o.id=v.object join fields f on f.project=o.project and f.class=o.class and f.id=v.field where o.project=? and f.fieldtype='user' and v.value!=''",
		project_id
	) or []
	for row in values:
		person = row["value"]
		if person not in people and mochi.text.valid(person, "entity"):
			people[person] = {"id": person, "name": person_name(person, project_id)}

	return {"data": {"people": list(people.values())}}

# person_name(id, project_id="") -> string: what a person is called: their
# entity's name, else the name the project's roster or their latest comment in
# it holds for them, else their entity's fingerprint; "" for an id that names
# no entity. Never a prefix of the id.
def person_name(id, project_id=""):
	if type(id) != "string" or not id:
		return ""
	entity = mochi.text.valid(id, "entity")
	if not entity and not mochi.text.valid(id, "fingerprint"):
		return ""
	name = mochi.entity.name(id)
	if name:
		return name
	if project_id:
		row = mochi.db.row("select name from subscribers where project=? and id=? and name!=''", project_id, id)
		if row:
			return row["name"]
		row = mochi.db.row("select c.name as name from comments c join objects o on o.id=c.object where o.project=? and c.author=? and c.name!='' order by c.created desc limit 1", project_id, id)
		if row:
			return row["name"]
	return mochi.entity.fingerprint(id) if entity else id

# ============================================================================
# Access Control
# ============================================================================

# Access levels for projects (from most to least permissive)
ACCESS_LEVELS = ["design", "write", "comment", "view"]

# Check if a user has cumulative access to a project at the given level
def access_owner(a, project_id, subject):
	"""Is subject the caller's own identity, or another holder of the "*"
	grant every owner-only action checks? access/set replaces a subject's
	rules wholesale, so re-levelling such a subject would strip that grant
	and leave the project unmanageable and undeletable."""
	if subject == a.user.identity.id:
		return True
	for rule in mochi.access.list.resource("project/" + project_id) or []:
		if rule.get("subject") == subject and rule.get("operation") == "*" and rule.get("grant"):
			return True
	return False

def check_project_access(user_id, project_id, level):
	resource = "project/" + project_id
	# One call rather than one per level: core settles each operation the same
	# way it would alone, but builds the subject list - which costs a
	# group-membership walk - once instead of once per level. broadcast_event
	# runs this per subscriber, so the walk was being repeated five times for
	# every recipient of every event.
	levels = ["view", "comment", "write", "design"]
	if level not in levels:
		return mochi.access.check.any(user_id, resource, ["*"])
	return mochi.access.check.any(user_id, resource, ["*"] + levels[levels.index(level):])

# access_ceiling(subject, resource, level, granter): make level the most the
# subject may do on resource. Its rules are replaced by an allow for every
# operation the level includes and a deny for each level above it ("none"
# denies all four), so its own rows decide every operation before a group's,
# "+"'s or "*"'s broader grant is reached. A group's "none" is a single "*"
# deny instead: core takes a group's "*" deny as a veto over every group's
# grant on the resource, where its denies of the four levels would lose to
# another group's allow, and a member of a group the owner gave no access
# would keep what another of their groups gives.
def access_ceiling(subject, resource, level, granter):
	included = ACCESS_LEVELS[ACCESS_LEVELS.index(level):] if level in ACCESS_LEVELS else []
	if subject.startswith("@") and level == "none":
		rules = {"*": False}
	else:
		rules = {op: op in included for op in ACCESS_LEVELS}
	# In one write, so a failure part way cannot leave the subject with some of
	# its rules or none.
	mochi.access.replace(subject, resource, rules, granter)

# access_veto(resource): give each group whose rules on resource allow nothing
# the single "*" deny a group's "No access" is (access_ceiling).
def access_veto(resource):
	groups = {}
	for rule in mochi.access.list.resource(resource) or []:
		subject = rule.get("subject") or ""
		if subject.startswith("@"):
			groups.setdefault(subject, []).append(rule)
	for subject, rules in groups.items():
		if [rule for rule in rules if rule.get("grant")]:
			continue
		if len(rules) == 1 and rules[0].get("operation") == "*":
			continue
		access_ceiling(subject, resource, "none", rules[0].get("granter") or "")

# access_widen(resource): after "*" is given a level, drop the deny of view "+"
# holds when that is all it holds, as a project made without readable has it.
# "+" decides before "*", so the row would keep every signed-in non-member out
# while anonymous visitors took the level; without it "+" falls through to
# "*", as the Access tab then shows. A level the owner gave "+" stays.
def access_widen(resource):
	rules = [r for r in (mochi.access.list.resource(resource) or []) if r.get("subject") == "+"]
	if len(rules) == 1 and rules[0].get("operation") == "view" and not rules[0].get("grant"):
		mochi.access.revoke("+", resource, "view")

# access_fold(rules) -> list: one rule per subject, in the order core lists
# them, whose operation is the level the subject's rows amount to: the "*" row
# of a holder of the wildcard, else the highest level allowed, else "none"
# with grant 0.
def access_fold(rules):
	order = []
	held = {}
	for rule in rules or []:
		subject = rule.get("subject", "")
		if subject not in held:
			order.append(subject)
			held[subject] = []
		held[subject].append(rule)
	folded = []
	for subject in order:
		chosen = None
		for rule in held[subject]:
			if rule.get("operation") == "*" and rule.get("grant"):
				chosen = rule
		if not chosen:
			# Lowest first, so the highest level allowed is the one left.
			for level in reversed(ACCESS_LEVELS):
				for rule in held[subject]:
					if rule.get("operation") == level and rule.get("grant"):
						chosen = rule
		if not chosen:
			chosen = dict(held[subject][0])
			chosen["operation"] = "none"
			chosen["grant"] = 0
		folded.append(chosen)
	return folded

# access_rewrite(resource): re-set every subject allowed anything on resource
# as a ceiling at the highest level it is allowed. A subject holding a "*"
# row, the owner's own among them, keeps its rows.
def access_rewrite(resource):
	rules = mochi.access.list.resource(resource) or []
	wildcard = {}
	for rule in rules:
		if rule.get("operation") == "*":
			wildcard[rule.get("subject")] = True
	for rule in access_fold(rules):
		subject = rule.get("subject")
		if subject in wildcard or rule.get("operation") not in ACCESS_LEVELS or not rule.get("grant"):
			continue
		access_ceiling(subject, resource, rule["operation"], rule.get("granter") or "")

# The swimlane half of a move arrives as {"field", "value"}: a JSON string over
# HTTP (core stringifies object values in a JSON body, and form callers encode
# it themselves) and a dict over P2P. Anything else reads as no row move.
def row_input(value):
	if type(value) == "string":
		value = json.decode(value, None) if value else None
	if type(value) != "dict":
		return "", ""
	field = value.get("field")
	row_value = value.get("value")
	return (field if type(field) == "string" else "", row_value if type(row_value) == "string" else "")

# Display name of the project's owner: their row in the roster, found by the
# owner's identity, which an owner records at creation and a replica takes from
# the owner's schema and sync batch. An owned project from before the identity
# was recorded falls back on the anchor subscriber row; a replica that has not
# heard it yet names nobody, since the roster's order there says nothing.
def project_owner_name(project_id):
	owner = get_owner_identity(project_id)
	if owner:
		row = mochi.db.row("select name from subscribers where project=? and id=?", project_id, owner)
		if row:
			return row["name"] or ""
	if not mochi.db.exists("select 1 from projects where id=? and owner=1", project_id):
		return ""
	row = mochi.db.row("select name from subscribers where project=? order by subscribed, rowid limit 1", project_id)
	return (row["name"] if row else "") or ""

# Forward a subscriber action to the project owner via P2P. `handled` names
# error keys the CALLER recovers from itself — those return the raw error
# dict instead of writing the response, so the caller can fall back (e.g. the
# phantom-comment cleanup in action_comment_delete).
def forward_to_owner(a, project_id, action, params, handled=None):
	result = owner_request(a.user, project_id, action, params)
	if result.get("error"):
		if handled and result["error"] in handled:
			return result
		respond(a, result)
		return None
	return result

# owner_request(user, project_id, action, params) -> {"data": answer} or
# {"error", "code", "args"}: ask the owner of a subscribed project to do action
# for user, over P2P, as the owner's event_request does it for a member. The
# owner's refusal is mapped onto what this app answers with (remote_answer).
# The action handlers (forward_to_owner) and the service events other apps
# send both forward through here.
def owner_request(user, project_id, action, params):
	return owner_ask(user.identity.name, project_id, action, params)

# owner_ask(name, project_id, action, params): owner_request for a caller
# known by display name alone, as a scheduled task is.
def owner_ask(name, project_id, action, params):
	server_row = mochi.db.row("select server from projects where id=?", project_id)
	server = server_row["server"] if server_row else ""
	peer = mochi.remote.peer(server) if server else None
	# Authorship is set from the authenticated P2P sender on the owner side, so
	# only the display name travels, never an identity the owner would trust.
	result = remote_dict(mochi.remote.request(project_id, "projects", "request", {
		"action": action,
		"params": params,
		"name": name,
	}, peer))
	if not result:
		return {"error": "errors.could_not_reach_project_owner", "code": 502, "args": {}}
	if result.get("error"):
		status, key, args = remote_answer(result, 502)
		return {"error": key, "code": status, "args": args}
	return {"data": result}

# respond(a, result) -> the owner's HTTP answer for what a do_* helper returned:
# its error as a translated label under its code, or the result as the data. The
# owner's action and a forwarded request then run one implementation, which
# validates every input before its first write.
def respond(a, result):
	if result.get("error"):
		a.error.label(result.get("code", 400), result["error"], **(result.get("args") or {}))
		return None
	return {"data": result}

# List access rules for a project
def action_access_list(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	# Only owner can manage access
	if project["owner"] != 1:
		a.error.label(403, "errors.access_denied")
		return
	if not mochi.access.check(a.user.identity.id, "project/" + project_id, "*"):
		a.error.label(403, "errors.access_denied")
		return

	# Get owner info
	owner = {"id": a.user.identity.id, "name": a.user.identity.name}

	resource = "project/" + project_id
	# A level is stored as one row per operation (access_ceiling); the list
	# shows each subject once, at its level.
	rules = access_fold(mochi.access.list.resource(resource))

	# Resolve names for rules and mark owner
	filtered_rules = []
	for rule in rules:
		subject = rule.get("subject", "")
		# Mark owner rules
		if subject == owner.get("id"):
			rule["owner"] = True
		# Resolve names for non-special subjects
		if subject and subject not in ("*", "+") and not subject.startswith("#"):
			if subject.startswith("@"):
				# Look up group name
				group_id = subject[1:]
				group = mochi.group.get(group_id)
				rule["name"] = group.get("name", group_id) if group else subject
			else:
				rule["name"] = person_name(subject, project_id)
		filtered_rules.append(rule)

	return {"data": {"rules": filtered_rules, "owner": owner}}

# Set access level for a subject
def action_access_set(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	# Only owner can manage access
	if project["owner"] != 1:
		a.error.label(403, "errors.access_denied")
		return
	if not mochi.access.check(a.user.identity.id, "project/" + project_id, "*"):
		a.error.label(403, "errors.access_denied")
		return

	subject = a.input("subject")
	level = a.input("level")

	if not subject:
		a.error.label(400, "errors.user_or_group_required")
		return
	if len(subject) > 255:
		a.error.label(400, "errors.subject_too_long")
		return
	if access_owner(a, project_id, subject):
		a.error.label(400, "errors.owner_access_fixed")
		return

	if not level:
		a.error.label(400, "errors.level_is_required")
		return

	if level not in ["view", "comment", "write", "design", "none"]:
		a.error.label(400, "errors.invalid_level")
		return

	# The level is a ceiling: what a group, "+" or "*" grants beyond it does
	# not reach the subject.
	access_ceiling(subject, "project/" + project_id, level, a.user.identity.id)
	if subject == "*" and level != "none":
		access_widen("project/" + project_id)

	# A level of "none", or replacing a broader rule, narrows access - drop
	# any subscriber the change cut off and purge their replica.
	subscribers_revalidate(project_id)

	return {"data": {"success": True}}

# Revoke access for a subject
def action_access_revoke(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	# Only owner can manage access
	if project["owner"] != 1:
		a.error.label(403, "errors.access_denied")
		return
	if not mochi.access.check(a.user.identity.id, "project/" + project_id, "*"):
		a.error.label(403, "errors.access_denied")
		return

	subject = a.input("subject")

	if not subject:
		a.error.label(400, "errors.user_or_group_required")
		return
	if len(subject) > 255:
		a.error.label(400, "errors.subject_too_long")
		return
	if access_owner(a, project_id, subject):
		a.error.label(400, "errors.owner_access_fixed")
		return

	resource = "project/" + project_id

	# Revoke all rules for this subject
	for op in ACCESS_LEVELS + ["*"]:
		mochi.access.revoke(subject, resource, op)

	# Removing a subject's rules narrows its access, or widens it to what a
	# group, "+" or "*" rule gives it once its own ceiling is gone - drop any
	# subscriber the change cut off, stop their fan-out, and tell their server
	# to purge its replica.
	subscribers_revalidate(project_id)

	return {"data": {"success": True}}

# ============================================================================
# Helper Functions
# ============================================================================

def resolve_project(a):
	"""Resolve project ID from param, handling fingerprints."""
	project_id = a.input("project")
	if not project_id:
		return None
	if mochi.text.valid(project_id, "fingerprint"):
		row = mochi.db.row("select id from projects where fingerprint=?", project_id)
		if row:
			return row["id"]
		return None
	return project_id

def get_project(project_id):
	"""Get project row by id, or None.

	Deliberately no fingerprint fallback: callers pass the result's id onward as
	project_id, so resolving a fingerprint here would hand back a row whose id
	is not the value that was asked for. resolve_project() is the fingerprint
	step, and every caller runs it first."""
	return mochi.db.row("select * from projects where id=?", project_id)

def require_project(a, level="view"):
	"""Resolve project, check existence and access. Returns (project_id, project) or (None, None) on error."""
	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return None, None
	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return None, None
	if project["owner"] == 1 and not check_project_access(a.user.identity.id, project_id, level):
		a.error.label(403, "errors.access_denied")
		return None, None
	return project_id, project

def log_activity(object_id, user, action, field="", oldvalue="", newvalue="", handle=None, events=None):
	"""Log an activity entry for an object and replicate it to subscribers
	when this host owns the project. Subscribers insert the same row by UID
	so the activity table stays a converged append-only log. Within a
	transaction (handle) the entry is written through it and its broadcast
	added to events, for events_commit."""
	database = handle or mochi.db
	activity_id = mochi.uid()
	now = mochi.time.now()
	database.execute(
		"insert into activity (id, object, user, action, field, oldvalue, newvalue, created) values (?, ?, ?, ?, ?, ?, ?, ?)",
		activity_id, object_id, user, action, field, str(oldvalue), str(newvalue), now
	)
	owned = database.row(
		"select o.project from objects o join projects p on p.id=o.project where o.id=? and p.owner=1",
		object_id
	)
	if owned:
		data = {
			"project": owned["project"], "id": activity_id, "object": object_id,
			"user": user, "action": action, "field": field,
			"oldvalue": str(oldvalue), "newvalue": str(newvalue), "created": now,
		}
		if events != None:
			events.append({"event": "activity/log", "data": data})
		else:
			broadcast_event(owned["project"], "activity/log", data)

# events_commit(project_id, events, handle): send subscribers the events a change
# gathered ({event, data}, in order) with its transaction (handle), then commit
# it. They are handed over while the transaction holds the write lock every
# change of an object takes its version under (version_take), so the project's
# broadcasts, which core numbers and each subscriber applies in turn, follow the
# order of its versions. Sent after the commit, a later change's could go
# first, and a copy holding its version would drop the earlier change, fields
# only that one wrote included. Core sends them as the transaction commits, in
# commit order, and none for a change rolled back; an older core sends each at
# once (broadcast_event). A subscriber failing the view check is dropped
# (subscribers_revalidate) once the change has committed.
def events_commit(project_id, events, handle):
	stale = False
	for event in events:
		if broadcast_event(project_id, event["event"], event["data"], None, handle):
			stale = True
	# Fault point "hold/commit": the seconds a change stays open after its
	# events go, so a flow has a pull they set going arrive before it commits.
	development_hold("hold/commit")
	handle.commit()
	if stale:
		subscribers_revalidate(project_id)

def project_creator(project_id):
	"""The identity that created the project, as core records it: the project
	entity's parent. Empty where this account does not hold the entity."""
	rows = mochi.entity.get(project_id)
	return rows[0]["parent"] if rows else ""

def get_owner_identity(project_id, handle=None):
	"""The identity that created the project, recorded on its row (on a
	replica, the one its owner names). A row with none recorded asks core; the
	earliest subscriber is no stand-in, since an owner need not be subscribed.
	Within a transaction (handle) the row is read through it."""
	row = (handle or mochi.db).row("select identity from projects where id=?", project_id)
	if row and row["identity"]:
		return row["identity"]
	return project_creator(project_id)

def get_object_display(project, obj, object_id):
	"""Build display title: '<project name> - <object title>'."""
	title_field_row = mochi.db.row("select title from classes where project=? and id=?", project["id"], obj["class"]) if obj else None
	title_field = title_field_row["title"] if title_field_row else ""
	title_row = mochi.db.row("select value from \"values\" where object=? and field=?", object_id, title_field) if title_field else None
	obj_title = title_row["value"] if title_row else ""
	return project["name"] + " - " + obj_title if obj_title else project["name"]

# occurrence(version, updated=None) -> the change of an object a watcher's
# notification is keyed on (notify_watchers): its version (version_take), which
# every event and answer of one change carries, else, from an owner that
# predates versions, the owner's time for it; empty from one that sends
# neither.
def occurrence(version, updated=None):
	if version != None:
		return "version:" + str(version)
	if updated:
		return "time:" + str(updated)
	return ""

# link_change(kind, target, linktype, created) -> the change a link's adding or
# removing (kind "link" or "unlink") is to its source, for notify_watchers: the
# link, (target, linktype), and the owner's time for it, which tells a link
# apart from one added again after a removal.
def link_change(kind, target, linktype, created):
	return kind + ":" + target + ":" + linktype + (":" + str(created) if created else "")

def notify_watchers(object_id, project_id, local_identity, user_id, body, change):
	"""Notify local user if they watch this object and didn't make the change.

	change names the one change told of - occurrence() for an edit, the
	comment's id, the link, the deletion - from what every delivery of it
	carries. The notifications app counts an event id once, so each delivery
	of one change is one notification and the next change another. Empty, from
	a sender that names none, keys it on the object alone."""
	if local_identity == user_id:
		return
	if not mochi.db.exists("select 1 from watchers where object=? and user=?", object_id, local_identity):
		return
	project = get_project(project_id)
	if not project:
		return
	obj = mochi.db.row("select number, class from objects where id=?", object_id)
	if not obj:
		return
	title = get_object_display(project, obj, object_id)
	notify("update/modified", object_id, title, body, object_url(project_id, object_id), "update/modified:" + object_id + (":" + change if change else ""), project["name"])

# notify_assigned(project_id, object_id, user, change): tell this user, user,
# that an item was assigned to them, keyed on the change that assigns (as
# notify_watchers keys), so an assignment after an unassignment counts. A
# replica raises it on the owner's values/update, and the owner's own value
# writer when a member assigns the owner (values_assigned).
def notify_assigned(project_id, object_id, user, change):
	project = get_project(project_id)
	obj = mochi.db.row("select number, class from objects where id=?", object_id)
	if not project or not obj:
		return
	title = get_object_display(project, obj, object_id)
	notify("assignment", object_id, title, mochi.app.label("notifications.body.assigned_to_you"), object_url(project_id, object_id), "assignment:" + object_id + ":" + user + (":" + change if change else ""), project["name"])

# values_notify(project_id, object_id, user_id, written, version): tell the
# owner of a project of the values user_id wrote to an item ({field: value}):
# that it was assigned to them where it was (values_assigned), else, while
# they watch it, that it was updated. Nothing for values the owner wrote.
def values_notify(project_id, object_id, user_id, written, version):
	if not written:
		return
	owner_id = get_owner_identity(project_id)
	if not values_assigned(project_id, object_id, owner_id, user_id, written, occurrence(version)):
		notify_watchers(object_id, project_id, owner_id, user_id, mochi.app.label("notifications.body.updated"), occurrence(version))

# comment_body(name, content) -> the body of the notification a comment raises,
# from its label, so each language words and punctuates it: the commenter's
# name, "Someone" where none is known, and the first 80 characters of what
# they wrote.
def comment_body(name, content):
	excerpt = text_cut(content.strip(), 80)
	return mochi.app.label("notifications.body.commented", name=name or mochi.app.label("notifications.mention.author_unknown"), excerpt=excerpt)

# values_assigned(project_id, object_id, owner, actor, written, change) ->
# whether the values actor wrote to an object ({field: value}) assign it to
# owner, this server's user, in a user field; when they do, and actor is
# someone else, owner is told (notify_assigned), as a replica tells its user of
# the owner's assignment.
def values_assigned(project_id, object_id, owner, actor, written, change):
	if not owner or owner == actor:
		return False
	row = mochi.db.row("select class from objects where id=? and project=?", object_id, project_id)
	if not row:
		return False
	for field, value in written.items():
		if value == owner and mochi.db.exists("select 1 from fields where project=? and class=? and id=? and fieldtype='user'", project_id, row["class"], field):
			notify_assigned(project_id, object_id, owner, change)
			return True
	return False

def mention_text(value, maximum):
	"""Clip a peer-supplied notification string. Non-strings become empty
	rather than aborting the handler, which Starlark has no way to catch."""
	if type(value) != "string":
		return ""
	return text_cut(value, maximum)

# The most people one comment's mentions list.
MENTIONS_MAXIMUM = 50

# mentions_input(value) -> the people a comment's client says it mentions, or
# None when it says nothing (an older client), which leaves the names in the
# text to decide (notify_mentions). The list arrives as JSON text in a form
# field, or as a list over P2P; only entity ids are kept, each once, at most
# MENTIONS_MAXIMUM.
def mentions_input(value):
	if value == None:
		return None
	if type(value) == "string":
		value = json.decode(value, None) if value else []
	if type(value) not in ("list", "tuple"):
		return []
	mentions = []
	for id in value:
		if type(id) == "string" and mochi.text.valid(id, "entity") and id not in mentions:
			mentions.append(id)
			if len(mentions) >= MENTIONS_MAXIMUM:
				break
	return mentions

# mention_token(name) -> how a mention of name is written in a comment: @[name],
# with "\" written "\\" and "]" written "\]" inside it, so a name holding a
# bracket ends the token where it should.
def mention_token(name):
	return "@[" + name.replace("\\", "\\\\").replace("]", "\\]") + "]"

def notify_mentions(object_id, project_id, content, author_id, author_name, comment, mentions=None, landed=False):
	"""Notify each @mentioned subscriber on their OWN host, naming the comment
	that mentions them, which keys the notification (event_mention_notify).

	The client names the people it mentions by id (mentions_input), so two
	members of one name are told apart; one that names none leaves it to the
	names written in the text, escaped or as older clients wrote them. A
	redelivered comment (landed) told by id tells only those its stored text
	names as well, so a frame's new list names nobody new.

	notify() writes into the calling principal's notification store - there is
	no recipient argument - so raising it here would tell the comment's author
	that they had been mentioned and tell the mentioned subscriber nothing.
	Same shape as forums and feeds: one message per recipient, each a member
	who may still see the project (recipients), since the excerpt is the
	comment's own text, and the owner, whose own message comes back to this
	server: a member's comment may name them."""
	project = get_project(project_id)
	obj = mochi.db.row("select number, class from objects where id=?", object_id)
	if not project or project["owner"] != 1 or not obj:
		return
	content_lower = content.lower()
	allowed, _ = recipients(project_id)
	owner = mochi.db.row("select id, name from subscribers where project=? and id=?", project_id, get_owner_identity(project_id))
	if owner:
		allowed = [{"id": owner["id"], "name": owner["name"]}] + allowed
	subscribers = [s for s in allowed if s["id"] != author_id]
	if not subscribers:
		return
	title = get_object_display(project, obj, object_id)
	excerpt = text_cut(content.strip(), 80)
	for sub in subscribers:
		name = sub.get("name")
		named = name and (mention_token(name).lower() in content_lower or ("@[" + name + "]").lower() in content_lower)
		if mentions == None:
			mentioned = named
		else:
			mentioned = sub["id"] in mentions and (named or not landed)
		if mentioned:
			mochi.message.send(
				{"from": project_id, "to": sub["id"], "service": "projects", "event": "mention/notify"},
				{"object": object_id, "comment": comment, "title": title, "excerpt": excerpt, "author": author_name}
			)

def event_mention_notify(e):
	"""Subscriber receives a mention notification from a project owner."""
	project_id = e.header("from")
	# Only for a project this user holds. Core authenticates "from" to an entity
	# the sender owns, so this drops mentions forged from a stranger's project.
	project = get_project(project_id)
	if not project:
		return
	title = mention_text(e.content("title"), 500)
	excerpt = mention_text(e.content("excerpt"), 200)
	# This handler runs on the recipient's host, so mochi.app.label resolves in
	# the recipient's own language.
	author = mention_text(e.content("author"), 255) or mochi.app.label("notifications.mention.author_unknown")
	object_id = e.content("object") or ""
	if object_id and not mochi.text.valid(str(object_id), "id"):
		object_id = ""
	# Build the link locally rather than trusting a sender-supplied url, so a
	# forged mention cannot carry an arbitrary target.
	url = object_url(project_id, object_id)
	body = mochi.app.label("notifications.body.mentioned_you", author=author, excerpt=excerpt)
	# Keyed on the comment that mentions, so a second comment's mention counts
	# and a redelivery of one does not; a sender that predates naming the
	# comment keys it on the object alone.
	key = "mention:" + (object_id or project_id)
	comment = e.content("comment")
	if object_id and identifier(comment):
		key += ":" + comment
	# Filed under the item it is about, so opening the item clears it.
	notify("mention", object_id or project_id, title, body, url, key, project["name"])

# Whether a move may promote the object in row (its id, class and parent, read
# under the move's lock) to the top level: one already there is left as it is,
# and one under a parent needs a class the hierarchy allows at the top level,
# as object/update requires for the same change. Reads go through handle.
def promotable(project_id, row, handle):
	if not row["parent"]:
		return True
	return handle.exists("select 1 from hierarchy where project=? and class=? and parent=''", project_id, row["class"])

def would_create_cycle(object_id, new_parent_id, handle=None):
	"""Check if setting new_parent_id as parent of object_id would create a cycle."""
	if not new_parent_id:
		return False
	current = new_parent_id
	# Cap the walk like get_all_descendants: write-time guards keep the tree
	# acyclic, but a pre-existing cycle among unrelated ancestors would
	# otherwise spin to the Starlark timeout. Treat exhaustion as a cycle.
	for _ in range(100):
		if current == object_id:
			return True
		if not current:
			return False
		parent_row = (handle or mochi.db).row("select parent from objects where id=?", current)
		current = parent_row["parent"] if parent_row else ""
	return True

# Makes `parent` the parent of the object in `row` (its id, class and parent),
# for a move or an update by `user`: the change must not make a cycle, and the
# hierarchy must allow the object's class under the new parent's class, ""
# being the top level. The object and its descendants then take the new
# parent's board column and row values, so it shows among its new siblings.
# Answers an error label and status, or None once the parent is set or when it
# was that one already. The values written are added to changes, which the
# caller passes to values_broadcast after telling subscribers of the parent.
# Every read and write goes through handle, the caller's open transaction, each
# object it changes takes its version for the change from versions
# (version_take), and the activity entry's broadcast is added to events
# (log_activity).
def object_reparent(project_id, row, parent, user, now, changes, versions, handle, events):
	object_id = row["id"]
	old_parent = row["parent"]
	if parent == old_parent:
		return None
	if parent and would_create_cycle(object_id, parent, handle):
		return ("errors.cannot_set_parent_would_create_a_cycle", 400)
	problem = hierarchy_check(project_id, row["class"], parent, handle)
	if problem:
		return problem
	object_set(object_id, {"parent": parent, "updated": now}, handle)
	version_take(versions, object_id, handle)
	log_activity(object_id, user, "moved", "parent", old_parent, parent, handle, events)
	if parent:
		parent_values = handle.rows('select field, value from "values" where object=?', parent) or []
		parent_val_map = {v["field"]: v["value"] for v in parent_values}
		views = handle.rows("select columns, rows from views where project=?", project_id) or []
		sync_fields = {}
		for view in views:
			if view["columns"]:
				sync_fields[view["columns"]] = parent_val_map.get(view["columns"], "")
			if view["rows"]:
				sync_fields[view["rows"]] = parent_val_map.get(view["rows"], "")
		values_cascade(project_id, [object_id] + get_all_descendants(object_id, 0, handle), sync_fields, now, changes, versions, handle)
	return None

# hierarchy_check(project_id, obj_class, parent, handle) -> an error label and
# status, or None when the hierarchy allows an object of obj_class under parent,
# "" being the top level, judged on the parent's class as handle reads it.
def hierarchy_check(project_id, obj_class, parent, handle):
	parent_class = ""
	if parent:
		parent_row = handle.row("select class from objects where id=? and project=?", parent, project_id)
		if not parent_row:
			return ("errors.parent_object_not_found", 404)
		parent_class = parent_row["class"]
	if not handle.exists("select 1 from hierarchy where project=? and class=? and parent=?", project_id, obj_class, parent_class):
		return ("errors.parent_hierarchy_disallowed", 400)
	return None

# children_check(project_id, object_id, obj_class, handle) -> (key, code) or
# None: whether each of the object's children may stay under it once it is of
# obj_class, read through handle, the change's transaction. A class change must
# not leave children the hierarchy no longer allows under it.
def children_check(project_id, object_id, obj_class, handle):
	for child in handle.rows("select distinct class from objects where project=? and parent=?", project_id, object_id) or []:
		if not handle.exists("select 1 from hierarchy where project=? and class=? and parent=?", project_id, child["class"], obj_class):
			return ("errors.class_hierarchy_disallowed", 400)
	return None

# values_cascade(project_id, ids, values, now, changes, versions, handle): give
# each object of ids those of values ({field: value}) its own class has the
# field for and accepts, and leave it the rest. Fields are per class, so a child
# of another class may lack the field, or not offer the option, its parent's
# move names. Each object whose values change is added to changes as {"id",
# "values", "updated", "version"}, its version for the change taken from
# versions (version_take). Every read and write goes through handle, the
# change's transaction.
def values_cascade(project_id, ids, values, now, changes, versions, handle):
	accepted = {}
	for object_id in ids:
		row = handle.row("select class from objects where id=? and project=?", object_id, project_id)
		if not row:
			continue
		taken = {}
		for field, value in values.items():
			key = (row["class"], field)
			if key not in accepted:
				accepted[key] = handle.exists("select 1 from fields where project=? and class=? and id=?", project_id, row["class"], field) and validate_field_value(project_id, row["class"], field, value, handle) == None
			if not accepted[key]:
				continue
			current = handle.row("select value from \"values\" where object=? and field=?", object_id, field)
			if (current["value"] if current else "") == value:
				continue
			value_merge(object_id, field, value, handle)
			taken[field] = value
		if taken:
			object_set(object_id, {"updated": now}, handle)
			changes.append({"id": object_id, "values": taken, "updated": now, "version": version_take(versions, object_id, handle)})

# values_broadcast(project_id, changes, user, events): add to events, for
# events_commit, the values/update events that tell subscribers the values
# values_cascade wrote, one per object, with the owner's time and the object's
# version. Marked sync, as the owner notifies no watcher of an object a cascade
# reached either.
def values_broadcast(project_id, changes, user, events):
	for change in changes:
		events.append({"event": "values/update", "data": {
			"project": project_id, "id": change["id"], "updated": change["updated"],
			"values": change["values"], "user": user, "sync": True, "version": change["version"],
		}})

def get_all_descendants(object_id, depth=0, handle=None):
	"""Get all descendant object IDs recursively, through handle when one is
	given."""
	if depth >= 100:
		return []
	result = []
	children = (handle or mochi.db).rows("select id from objects where parent=?", object_id)
	for child in (children or []):
		result.append(child["id"])
		result.extend(get_all_descendants(child["id"], depth + 1, handle))
	return result

def delete_object_cascade(project_id, object_id, user=""):
	"""Delete an object and every object of the project under it, children
	before their parents, each with a broadcast."""
	for current in reversed(tree_collect(object_id, "select id from objects where parent=? and project=?", project_id, "select count(*) as count from objects where project=?", project_id)):
		delete_object_local(project_id, current)
		broadcast_event(project_id, "object/delete", {"project": project_id, "id": current, "user": user})

# tree_collect(root, children, scope, size, bound) -> root and every row under
# it, breadth-first, each once: children is the query answering a row's
# children (its parent, then scope), size the one counting the rows there may
# be (bound). Collected over a visited set before anything is deleted, so a
# parent loop - an object or a comment its own parent, or two naming each
# other, which an owner can send a replica - ends rather than recursing
# without end.
def tree_collect(root, children, scope, size, bound):
	order = [root]
	seen = {root: True}
	level = [root]
	for _ in range(mochi.db.row(size, bound)["count"] + 1):
		following = []
		for parent in level:
			for child in mochi.db.rows(children, parent, scope) or []:
				if child["id"] not in seen:
					seen[child["id"]] = True
					following.append(child["id"])
		if not following:
			break
		order.extend(following)
		level = following
	return order

# Delete an object's attachments, or with kind "comment" a comment's. `preserve`
# keeps rows whose bytes live here (entity == ""): resync repair may drop
# references to files hosted elsewhere but must never destroy this replica's
# own uploads, which may be the only copy.
def prune_attachments(object_id, project_id, preserve, kind="object"):
	kept = 0
	for att in (attachment_list(object_id, project_id, kind) or []):
		if preserve and not att["entity"]:
			kept += 1
			continue
		attachment_delete(att["id"])  # attachment-ok: rows of an object or comment its gated caller is deleting, listed under the project
	if kept:
		mochi.log.debug("prune_attachments: kept " + str(kept) + " locally-stored attachment(s) for " + str(object_id))

# delete_object_local(project_id, object_id, preserve=False) deletes one object
# and every row hanging off it, children of the object row before it for their
# foreign keys: the owner's delete (delete_object_cascade), a subscriber's own
# once its owner has agreed, and a replica's object/delete all go through here,
# so a table added later cannot be left out of one of them.
def delete_object_local(project_id, object_id, preserve=False):
	row_remove("requests", "object=?", [object_id])
	prune_attachments(object_id, project_id, preserve)
	row_remove("watchers", "object=?", [object_id])
	mochi.db.execute("delete from activity where object=?", object_id)
	delete_object_comments(object_id, project_id, preserve)
	values_remove_object(object_id)
	row_remove("links", "source=? or target=?", [object_id, object_id])
	row_remove("objects", "id=? and project=?", [object_id, project_id])

# object_replicate(project_id, answer, obj_class, parent, title, title_field,
# user_id) writes the replica's copy of an object the owner has just created
# for this user, from the owner's answer, and returns whether it did. The owner
# names the id: one not in the shape mochi.uid() mints, or one naming a comment
# or another project's object, is refused, since the title, the watcher and any
# values the caller sets next would otherwise land on that row. The canonical
# number, rank and timestamps are taken from the answer so every subscriber
# agrees on the order, reduced to their types; an old owner replying without
# them gets local now(). The values the owner stored with it are its answer's
# values, not the ones this server sent.
def object_replicate(project_id, answer, obj_class, parent, title, title_field, user_id):
	if type(answer) != "dict":
		return False
	object_id = answer.get("id")
	if not identifier(object_id) or foreign_object(object_id, project_id):
		return False
	now = mochi.time.now()
	version = owner_version(answer.get("version")) or 0
	if not mochi.db.exists("select 1 from objects where id=?", object_id):
		object_merge({"id": object_id, "project": project_id, "class": obj_class, "number": safe_int(answer.get("number")), "parent": parent, "rank": rank_copy(answer.get("rank")), "created": safe_int(answer.get("created")) or now, "updated": safe_int(answer.get("updated")) or now, "version": version})
	# The create's broadcast, and a later change's, may have landed first: the
	# values of a copy past the answer's version then stand.
	if not mochi.db.exists("select 1 from objects where id=? and version>?", object_id, version):
		if title and title_field:
			value_merge(object_id, title_field, title)
		values = answer.get("values")
		if type(values) == "dict" and object_bound(project_id, object_id):
			for field, value in values.items():
				value_write(project_id, object_id, field, value)
	row_set("projects", "id=?", [project_id], {"updated": now})
	# Auto-watch creator locally so subscriber gets notifications
	row_merge("watchers", ["object", "user"], {"object": object_id, "user": user_id, "created": now})
	return True

# ============================================================================
# Object Actions
# ============================================================================

def action_object_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	# Get filter params
	class_filter = a.input("class")
	parent_filter = a.input("parent")

	# Build query
	query = "select o.id, o.project, o.class, o.number, o.parent, o.rank, o.created, o.updated from objects o where o.project=?"
	params = [project_id]

	if class_filter:
		query += " and o.class=?"
		params.append(class_filter)

	if parent_filter:
		query += " and o.parent=?"
		params.append(parent_filter)

	query += " order by o.rank asc, o.created desc, o.id desc"

	rows = mochi.db.rows(query, *params) or []

	# Batch-fetch all values for the returned objects
	values_map = {}
	if rows:
		object_ids = [row["id"] for row in rows]
		all_values = rows_in("select object, field, value from \"values\" where object in (", object_ids, ")")
		for v in all_values:
			if v["object"] not in values_map:
				values_map[v["object"]] = {}
			values_map[v["object"]][v["field"]] = v["value"]

	objects = []
	for row in rows:
		objects.append({
			"id": row["id"],
			"project": row["project"],
			"class": row["class"],
			"number": row["number"],
			"parent": row["parent"],
			"rank": row["rank"],
			"created": row["created"],
			"updated": row["updated"],
			"values": values_map.get(row["id"], {}),
		})

	# Get watched object IDs for the local user
	watched = mochi.db.rows(
		"select w.object from watchers w join objects o on o.id=w.object where o.project=? and w.user=?",
		project_id, a.user.identity.id) or []

	return {"data": {"objects": objects, "watched": [w["object"] for w in watched], "people": objects_people(project_id, objects)}}

# objects_people(project_id, objects) -> {id: name}: the name of every person a
# user field of the objects names, resolved here (person_name), so the clients
# name a person in one place whether or not the project's roster holds them: a
# replica has no roster of its own, and a person picked from the directory
# need never have joined.
def objects_people(project_id, objects):
	user = {}
	for f in mochi.db.rows("select class, id from fields where project=? and fieldtype='user'", project_id) or []:
		user[(f["class"], f["id"])] = True
	people = {}
	for obj in objects:
		for field, value in obj["values"].items():
			if value and (obj["class"], field) in user and value not in people and mochi.text.valid(value, "entity"):
				people[value] = person_name(value, project_id)
	return people

def action_object_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	obj_class = a.input("class")
	parent = a.input("parent") or ""
	title = a.input("title") or ""

	if check_length(title, 500):
		a.error.label(400, "errors.title_too_long")
		return

	# A JSON body's object arrives as its JSON text; a form sends the text.
	values, problem = create_values(a.input("values"))
	if problem:
		a.error.label(400, problem)
		return

	return respond(a, object_create(a.user, project_id, project, {"class": obj_class, "parent": parent, "title": title, "values": values}))

def action_object_get(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select * from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	project = get_project(project_id)

	# Get values
	values = {}
	value_rows = mochi.db.rows("select field, value from \"values\" where object=?", object_id) or []
	for v in value_rows:
		values[v["field"]] = v["value"]

	# Get links
	links = mochi.db.rows("select target, linktype, created from links where source=?", object_id) or []
	linked_by = mochi.db.rows("select source, linktype, created from links where target=?", object_id) or []

	# Check if user is watching
	watching = mochi.db.exists("select 1 from watchers where object=? and user=?", object_id, a.user.identity.id)

	# The user has seen the item: its notifications, filed under it (notify),
	# are read. A mention reaches someone who does not watch it too.
	mochi.service.call("notifications", "clear/object", object_id)

	# Get requests (merge requests etc.)
	requests = mochi.db.rows("select " + REQUEST_COLUMNS + " from requests where object=?", object_id) or []

	# Get comment count
	comment_row = mochi.db.row("select count(*) as count from comments where object=?", object_id)
	comment_count = comment_row["count"] if comment_row else 0

	return {"data": {
		"object": {
			"id": row["id"],
			"project": row["project"],
			"class": row["class"],
			"number": row["number"],
			"parent": row["parent"],
			"created": row["created"],
			"updated": row["updated"],
			"readable": project["prefix"] + "-" + str(row["number"])
		},
		"values": values,
		"outgoing": links,
		"incoming": linked_by,
		"watching": watching,
		"requests": requests,
		"comments": {"count": comment_count},
	}}

# object_update(project_id, row, parent, new_class, user_id) -> the answer, or
# {"error", "code"}: give the object in row the parent (None keeps it) and class
# (None or "" keeps it) an update action or a forwarded one asks for. The
# object's id, class and parent are read again under the lock, since a move or
# an update beside this one may have changed them since row was read, and the
# hierarchy, whether anything changes and the activity's old values are judged
# on what it holds then. The hierarchy is judged on the class and parent the
# object ends with: a new class under the parent it keeps, or under the one it
# takes, which the reparent judges. The class is written first, so the
# reparent's cascade gives the object the values its new class holds. A new
# parent names no place among its children, so the object goes after the last
# of them, under the write lock that mints its key, with the values the
# reparent cascades, in one transaction; subscribers are told before it commits
# (events_commit). The answer names the parent, class and keys written, with
# the owner's time and the object's version for them (version_take), which the
# subscriber that forwarded the update writes.
def object_update(project_id, row, parent, new_class, user_id):
	object_id = row["id"]
	now = change_time()
	changes = []
	events = []
	ranks = []
	versions = {}
	if parent:
		reparent_hold()
	handle = mochi.db.transaction()
	row = handle.row("select id, class, parent from objects where id=? and project=?", object_id, project_id)
	if not row:
		handle.rollback()
		return {"error": "errors.object_not_found", "code": 404}
	target = new_class if new_class else row["class"]
	moved = parent != None and parent != row["parent"]
	if target != row["class"]:
		problem = None if moved else hierarchy_check(project_id, target, row["parent"], handle)
		if problem and problem[1] == 400:
			problem = ("errors.class_hierarchy_disallowed", 400)
		if not problem:
			problem = children_check(project_id, object_id, target, handle)
		if problem:
			handle.rollback()
			return {"error": problem[0], "code": problem[1]}
		object_set(object_id, {"class": target}, handle)
		log_activity(object_id, user_id, "updated", "class", row["class"], target, handle, events)
	if moved:
		problem = object_reparent(project_id, {"id": object_id, "class": target, "parent": row["parent"]}, parent, user_id, now, changes, versions, handle, events)
		if problem:
			handle.rollback()
			return {"error": problem[0], "code": problem[1]}
		key = rank_after_all(project_id, object_id, handle)
		handle.execute("update objects set rank=? where id=?", key, object_id)
		ranks.append({"id": object_id, "rank": key, "updated": now})
	object_set(object_id, {"updated": now}, handle)
	version = version_take(versions, object_id, handle)
	for r in ranks:
		r["version"] = version

	parent = parent if parent != None else row["parent"]
	events.append({"event": "object/update", "data": {
		"project": project_id, "id": object_id, "parent": parent, "class": target, "version": version,
		"user": user_id, "updated": now,
	}})
	# After the parent: a value names an object, which a subscriber pulls the
	# project for when it lacks one.
	values_broadcast(project_id, changes, user_id, events)
	rank_broadcast(project_id, ranks, now, user_id, events)
	events_commit(project_id, events, handle)
	return {"success": True, "updated": now, "version": version, "parent": parent, "class": target, "ranks": ranks}

# update_answer(project_id, object_id, answer, parent, new_class): write to this
# copy what the owner's answer to a forwarded update says it wrote, with the
# owner's time, so this copy's updated does not run ahead of the owner's next
# object/update. An answer carrying the object's version is written only past
# the copy's (answer_claim); one from an owner that predates versions, only
# when no older than the copy's time. An owner that predates naming the parent
# and class it wrote is taken to have written those asked for (parent and
# new_class). A class this copy does not hold yet, from a class event that has
# not landed, would fail the write's foreign key after the owner made the
# change, so it is left to a pull of the project, which brings both, put off
# past the request (resync_defer): a pull runs for up to SCHEMA_TIME, longer
# than a client waits.
def update_answer(project_id, object_id, answer, parent, new_class):
	answer = answer if type(answer) == "dict" else {}
	now = owner_time(answer.get("updated")) or mochi.time.now()
	version = owner_version(answer.get("version"))
	if type(answer.get("parent")) == "string":
		parent = answer["parent"]
	if type(answer.get("class")) == "string":
		new_class = answer["class"]
	changes = {"updated": now}
	if parent != None:
		changes["parent"] = parent
	pull = False
	if new_class:
		if mochi.db.exists("select 1 from classes where project=? and id=?", project_id, new_class):
			changes["class"] = new_class
		else:
			pull = True
	handle = mochi.db.transaction()
	missing = False
	if version != None:
		# A class left to the pull leaves the copy short of the change, so its
		# version is not recorded and the broadcast still lands.
		if answer_claim(project_id, object_id, version, not pull, handle):
			for r in sequence(answer.get("ranks")):
				if type(r) == "dict" and r.get("id") == object_id and rank_valid(r.get("rank")):
					changes["rank"] = r["rank"]
			object_set(object_id, changes, handle)
	else:
		local = handle.row("select updated from objects where id=? and project=?", object_id, project_id)
		if not local or (local["updated"] or 0) > now:
			handle.rollback()
			if pull:
				resync_defer(project_id, False, 0)
			return
		object_set(object_id, changes, handle)
		missing = ranks_apply(project_id, answer.get("ranks"), now, True, handle)[1]
	handle.commit()
	if pull or missing:
		resync_defer(project_id, False, 0)

def action_object_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	object_id = a.input("object")

	if project["owner"] != 1:
		params = {"project": project_id, "object": object_id}
		p = a.input("parent")
		if a.input("parent") != None:
			params["parent"] = p
		c = a.input("class")
		if c:
			params["class"] = c
		result = forward_to_owner(a, project_id, "object/update", params)
		if result and object_bound(project_id, object_id):
			update_answer(project_id, object_id, result.get("data"), p, c)
		return result

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_object_update(project_id, project, {"object": object_id, "parent": a.input("parent"), "class": a.input("class")}, a.user.identity.id))

def action_object_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	object_id = a.input("object")

	if project["owner"] != 1:
		result = forward_to_owner(a, project_id, "object/delete", {
			"project": project_id, "object": object_id,
		})
		if result and object_bound(project_id, object_id):
			delete_object_local(project_id, object_id)
		return result

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_object_delete(project_id, project, {"object": object_id}, a.user.identity.id))

def action_object_move(a):
	"""Quick action to move object to a new status and/or rank (for drag-drop)."""

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	# int() on a non-integer aborts the handler with a 500, so validate the
	# rank up front for both the owner and forwarding branches below.
	if a.input("rank") != None and not mochi.text.valid(str(a.input("rank")), "integer"):
		a.error.label(400, "errors.invalid_value")
		return

	object_id = a.input("object")

	# The column (field and value; clear empties it, an empty value keeps it),
	# the lane, the parent and the place a drop names, as the owner's
	# do_object_move takes them.
	params = {
		"project": project_id, "object": object_id,
		"field": a.input("field") or "", "value": a.input("value"),
		"rank": a.input("rank"),
	}
	rf, rv = row_input(a.input("row"))
	if rf:
		params["row"] = {"field": rf, "value": rv}
	parent = a.input("parent")
	if parent != None:
		params["parent"] = parent
	sp = a.input("scope")
	if sp == None:
		sp = parent
	if sp != None:
		params["scope"] = sp
	for side in ["after", "before"]:
		if a.input(side):
			params[side] = a.input(side)
	if a.input("promote") == "true":
		params["promote"] = "true"
	if a.input("clear") == "true":
		params["clear"] = "true"

	if project["owner"] != 1:
		result = forward_to_owner(a, project_id, "object/move", params)
		if result and object_bound(project_id, object_id):
			move_answer(project_id, object_id, result.get("data"))
		return result

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_object_move(project_id, project, params, a.user.identity.id))

# object_move(project_id, row, move, user_id, notify=False) -> the answer, or
# {"error", "code", "args"}: move the object row names (its id) as a move action
# or a forwarded one asks. move holds the field and value of the column it goes
# into (clear empties it, an empty value keeps it), its lane as lane and row,
# the parent it goes under (None keeps it) or promote to the top level, and its
# place (move_rank): after and before, the objects it was dropped between, or
# rank, a position within scope, which is the parent when none is named. The
# object's id, class and parent are read again under the lock, since a move or
# an update beside this one may have changed them since row was read, and the
# promote's hierarchy, every value the move writes (move_check), whether the
# parent changes and the activity's old values are judged on what it holds
# then, before anything is written. The parent, the values, the lane and the
# keys are written in one transaction, under the write lock its keys are minted
# under, so a failure leaves no change subscribers are not told of; they are
# told before it commits (events_commit). notify tells the owner of the values
# it wrote (values_notify), once it has. The answer names
# the parent and values the move wrote and every key, with the owner's time and
# the object's version for the move (version_take).
def object_move(project_id, row, move, user_id, notify=False):
	object_id = row["id"]
	field = move["field"]
	parent = move["parent"]
	scope = move["scope"] if move["scope"] != None else parent
	now = change_time()
	changes = []
	events = []
	if parent:
		reparent_hold()
	handle = mochi.db.transaction()
	versions = {}
	row = handle.row("select id, class, parent from objects where id=? and project=?", object_id, project_id)
	if not row:
		handle.rollback()
		return {"error": "errors.object_not_found", "code": 404}
	if move["promote"] and not promotable(project_id, row, handle):
		handle.rollback()
		return {"error": "errors.parent_hierarchy_disallowed", "code": 400}
	invalid = move_check(project_id, row["class"], field, move["value"], move["lane"], move["row"], move["clear"], handle) or move_place_check(object_id, move["after"], move["before"])
	if invalid:
		handle.rollback()
		return {"error": invalid["key"], "args": invalid.get("args"), "code": 400}
	parent_changed = False
	if parent != None:
		problem = object_reparent(project_id, row, parent, user_id, now, changes, versions, handle, events)
		if problem:
			handle.rollback()
			return {"error": problem[0], "code": problem[1]}
		parent_changed = parent != row["parent"]

	# The value it moves into: none for a clear, the one sent, or its own, which
	# the reparent above may have given it.
	current = handle.row("select value from \"values\" where object=? and field=?", object_id, field)
	old_value = current["value"] if current else ""
	target_value = "" if move["clear"] else (move["value"] if move["value"] else old_value)
	# Fault point "fail/column": the owner keeps the object's value whatever
	# the move asks, as a broken owner may.
	if development("fail/column", False):
		target_value = old_value
	value_changed = old_value != target_value
	if value_changed:
		value_merge(object_id, field, target_value, handle)
		log_activity(object_id, user_id, "updated", field, old_value, target_value, handle, events)

	# The lane, for a drop in a board's swimlane
	lane = move["lane"]
	lane_changed = False
	if lane:
		current = handle.row("select value from \"values\" where object=? and field=?", object_id, lane)
		old_lane = current["value"] if current else ""
		if old_lane != move["row"]:
			value_merge(object_id, lane, move["row"], handle)
			log_activity(object_id, user_id, "updated", lane, old_lane, move["row"], handle, events)
			lane_changed = True

	# A promote clears the parent, for a child dragged to a column or lane
	if move["promote"]:
		current = handle.row("select parent from objects where id=?", object_id)
		old_parent = current["parent"] if current else ""
		if old_parent:
			object_set(object_id, {"parent": ""}, handle)
			log_activity(object_id, user_id, "moved", "parent", old_parent, "", handle, events)
			parent = ""
			parent_changed = True

	ranks = move_rank(project_id, object_id, {
		"field": field, "value": target_value, "lane": lane, "row": move["row"], "parent": scope, "class": row["class"],
	}, {"after": move["after"], "before": move["before"], "rank": move["rank"]}, value_changed, versions, handle)

	# Cascade the column and lane to the descendants that take them
	updated_values = {}
	if value_changed:
		updated_values[field] = target_value
	if lane_changed:
		updated_values[lane] = move["row"]
	if updated_values:
		values_cascade(project_id, get_all_descendants(object_id, 0, handle), updated_values, now, changes, versions, handle)
	object_set(object_id, {"updated": now}, handle)
	# A move counts as a change of the object whatever it wrote, as its time
	# moves on.
	version = version_take(versions, object_id, handle)
	final = handle.row("select parent from objects where id=?", object_id)

	# Subscribers learn a new parent the way object/update tells them of one.
	if parent_changed:
		events.append({"event": "object/update", "data": {
			"project": project_id, "id": object_id, "parent": final["parent"],
			"class": row["class"], "user": user_id, "updated": now, "version": version,
		}})
	values_broadcast(project_id, changes, user_id, events)
	if updated_values:
		events.append({"event": "values/update", "data": {
			"project": project_id, "id": object_id, "updated": now,
			"values": updated_values, "user": user_id, "version": version,
		}})
	# The keys the move wrote: the moved object's, with the time it changed, and
	# any a tied neighbour or a spread took.
	for r in ranks:
		if r["id"] == object_id:
			r["updated"] = now
	rank_broadcast(project_id, ranks, now, user_id, events)
	events_commit(project_id, events, handle)
	if notify:
		values_notify(project_id, object_id, user_id, updated_values, version)

	# The values the move wrote on the object, those its new parent gave it
	# first, for the subscriber that forwarded it to write as they are.
	written = {}
	for change in changes:
		if change["id"] == object_id:
			written.update(change["values"])
	if field:
		written[field] = target_value
	if lane:
		written[lane] = move["row"]
	return {"success": True, "ranks": ranks, "updated": now, "parent": final["parent"], "values": written, "version": version}

# move_answer(project_id, object_id, answer): write to this copy what the
# owner's answer to a forwarded move says it wrote: the object's parent and
# values and every key, with the owner's time, so this copy's updated does not
# run ahead of the owner's next object/update. With the object's version, each
# object is written only past the copy's version for it (answer_claim, and
# ranks_apply for the keys of the others); from an owner that predates
# versions, only when the answer is no older than the copy's time. An owner
# that predates naming the parent and values it wrote may not have written
# those asked for, so nothing is written: its broadcasts bring the move.
def move_answer(project_id, object_id, answer):
	answer = answer if type(answer) == "dict" else {}
	now = owner_time(answer.get("updated"))
	if not now or type(answer.get("parent")) != "string" or type(answer.get("values")) != "dict":
		return
	version = owner_version(answer.get("version"))
	handle = mochi.db.transaction()
	if version != None:
		ranks = []
		changes = {"parent": answer["parent"], "updated": now}
		for r in sequence(answer.get("ranks")):
			if type(r) == "dict" and r.get("id") == object_id:
				if rank_valid(r.get("rank")):
					changes["rank"] = r["rank"]
			else:
				ranks.append(r)
		if answer_claim(project_id, object_id, version, True, handle):
			answer_values(project_id, object_id, answer["values"], handle)
			object_set(object_id, changes, handle)
	else:
		ranks = answer.get("ranks")
		local = handle.row("select updated from objects where id=? and project=?", object_id, project_id)
		if local and (local["updated"] or 0) <= now:
			answer_values(project_id, object_id, answer["values"], handle)
			object_set(object_id, {"parent": answer["parent"], "updated": now}, handle)
	# The keys the owner wrote, any it untied or spread, so this copy orders the
	# objects as the owner does.
	missing = ranks_apply(project_id, ranks, now, True, handle)[1]
	handle.commit()
	if missing:
		resync_defer(project_id, False, 0)

# answer_values(project_id, object_id, values, handle): write the values an
# owner's answer names for object_id, each a string a field may hold
# (value_refused), through handle.
def answer_values(project_id, object_id, values, handle):
	for field, value in values.items():
		value_write(project_id, object_id, field, value, handle)

# answer_claim(project_id, object_id, version, record, handle) -> whether this
# copy takes what an owner's answer to a forwarded change says it wrote of
# object_id at version: only when the copy's version is not past it, since a
# later change's broadcast may have landed first. At the version itself, one of
# the change's own events has landed, and the answer, the whole of what the
# change wrote of the object, brings what the others carry. With record, the
# copy keeps the version only when it is the next after its own: it then holds
# every change before it, where one still on its way would be dropped as
# older. An answer further ahead is written without it, and the broadcasts
# between bring the copy up to it. Reads and writes go through handle.
def answer_claim(project_id, object_id, version, record, handle):
	local = handle.row("select version from objects where id=? and project=?", object_id, project_id)
	if not local or (local["version"] or 0) > version:
		return False
	if record and (local["version"] or 0) == version - 1:
		object_set(object_id, {"version": version}, handle)
	return True

# ============================================================================
# Value Actions
# ============================================================================

def action_value_set(a):
	"""Set a single field value."""

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		result = forward_to_owner(a, project_id, "value/set", {
			"project": project_id, "object": a.input("object"),
			"field": a.input("field"), "value": a.input("value") or "",
		})
		if result and object_bound(project_id, a.input("object")):
			# Update local cache so subsequent reads reflect the change
			values_answer(project_id, a.input("object"), result.get("data"), {a.input("field"): a.input("value") or ""})
		return result

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_value_set(project_id, project, {"object": a.input("object"), "field": a.input("field"), "value": a.input("value") or ""}, a.user.identity.id))

# values_write(project_id, object_id, values, user_id) -> (written, version,
# now): write values ({field: value}, each checked already) to the object in one
# transaction, logging each that changes and raising the object's version once
# for the change (version_take); subscribers are told before it commits
# (events_commit), in one values/update with the owner's time and the version.
# written holds the values that changed, and version is None when none did.
def values_write(project_id, object_id, values, user_id):
	now = mochi.time.now()
	events = []
	written = {}
	version = None
	handle = mochi.db.transaction()
	for field, value in values.items():
		old = handle.row("select value from \"values\" where object=? and field=?", object_id, field)
		old_value = old["value"] if old else ""
		if value == old_value:
			continue
		value_merge(object_id, field, value, handle)
		log_activity(object_id, user_id, "updated", field, old_value, value, handle, events)
		written[field] = value
	if written:
		object_set(object_id, {"updated": now}, handle)
		version = version_take({}, object_id, handle)
		events.append({"event": "values/update", "data": {
			"project": project_id, "id": object_id, "values": written,
			"user": user_id, "updated": now, "version": version,
		}})
	events_commit(project_id, events, handle)
	return written, version, now

# values_watch(object_id, written, types, now): have each user a value set
# assigns, in a user field ({field: fieldtype} in types), watch the object.
def values_watch(object_id, written, types, now):
	for field, value in written.items():
		if types.get(field) == "user" and value:
			row_merge("watchers", ["object", "user"], {"object": object_id, "user": value, "created": now})

# values_answer(project_id, object_id, answer, sent): write to this copy what
# the owner's answer to a forwarded value set says it wrote, past the copy's
# version for the object (answer_claim) with the owner's time. An owner that
# predates naming them is taken to have written the values sent.
def values_answer(project_id, object_id, answer, sent):
	answer = answer if type(answer) == "dict" else {}
	written = answer.get("values")
	if type(written) != "dict":
		# Each value meets the rule the owner applied (validate_field_value)
		# against this copy's design, and the replica's own (value_write).
		row = mochi.db.row("select class from objects where id=? and project=?", object_id, project_id)
		for field, value in sent.items():
			if row and validate_field_value(project_id, row["class"], field, value) == None:
				value_write(project_id, object_id, field, value)
		return
	version = owner_version(answer.get("version"))
	if version == None:
		return
	handle = mochi.db.transaction()
	if answer_claim(project_id, object_id, version, True, handle):
		answer_values(project_id, object_id, written, handle)
		updated = owner_time(answer.get("updated"))
		if updated:
			object_set(object_id, {"updated": updated}, handle)
	handle.commit()

# ============================================================================
# Link Actions
# ============================================================================

def action_link_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	# Each linked object's title is the value of its class's own title field,
	# which a design may name as any field, or none.
	outgoing = mochi.db.rows("""
		select l.target, l.linktype, l.created, o.number, o.class, v.value as title
		from links l
		join objects o on o.id = l.target
		left join classes c on c.project = o.project and c.id = o.class
		left join "values" v on v.object = l.target and v.field = c.title
		where l.source=?
	""", object_id) or []

	incoming = mochi.db.rows("""
		select l.source, l.linktype, l.created, o.number, o.class, v.value as title
		from links l
		join objects o on o.id = l.source
		left join classes c on c.project = o.project and c.id = o.class
		left join "values" v on v.object = l.source and v.field = c.title
		where l.target=?
	""", object_id) or []

	return {"data": {"outgoing": outgoing, "incoming": incoming}}

def action_link_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "object": a.input("object"), "target": a.input("target"), "linktype": a.input("linktype")}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "link/create", params)

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_link_create(project_id, project, params, a.user.identity.id))

def action_link_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "object": a.input("object"), "target": a.input("target"), "linktype": a.input("linktype")}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "link/delete", params)

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_link_delete(project_id, project, params, a.user.identity.id))

# Build a recursive comment tree for an object
def object_comments(project_id, object_id, parent_id, depth):
	"""The whole thread for one object, nested from parent_id down.

	One query for every comment on the object and one for all of their
	attachments, rather than a query per comment per level: the recursive
	form cost ~2N queries on the comment-list hot path."""
	rows = mochi.db.rows(
		"select id, parent, author, name, content, created, edited from comments where object=? order by created desc",
		object_id
	) or []
	attachments = attachments_many([row["id"] for row in rows], project_id, "comment")
	children = {}
	for row in rows:
		key = row["parent"] or ""
		children[key] = children.get(key, []) + [row]
		row["attachments"] = attachments.get(row["id"], [])
	return comment_tree(children, parent_id or "", depth)

def comment_tree(children, parent_id, depth):
	if depth > 100:
		return []
	out = []
	for row in children.get(parent_id, []):
		row["children"] = comment_tree(children, row["id"], depth + 1)
		out.append(row)
	return out

# Delete a comment and every reply under it, with their attachments, children
# before their parents, each once (tree_collect).
def delete_comment_tree(comment_id, project_id):
	# Only ever touch a comment whose object is in this project - guards every
	# caller (event_comment_delete, do_comment_delete) against a cross-project
	# comment id or a cross-project parent pointer dragging in foreign comments.
	if not mochi.db.exists("select 1 from comments c join objects o on c.object=o.id where c.id=? and o.project=?", comment_id, project_id):
		return
	for current in reversed(tree_collect(comment_id, "select c.id as id from comments c join objects o on c.object=o.id where c.parent=? and o.project=?", project_id, "select count(*) as count from comments c join objects o on c.object=o.id where o.project=?", project_id)):
		for att in (attachment_list(current, project_id, "comment") or []):
			attachment_delete(att["id"])  # attachment-ok: a comment tree bound to the project above, deleted by a gated caller
		comment_remove(current)

# Delete all comments and their attachments for an object
def delete_object_comments(object_id, project_id, preserve=False):
	comments = mochi.db.rows("select id from comments where object=?", object_id) or []
	for c in comments:
		prune_attachments(c["id"], project_id, preserve, "comment")
	comments_remove_object(object_id)

# Delete all comment attachments for all objects in a project
def delete_project_comment_attachments(project_id):
	comments = mochi.db.rows(
		"select c.id from comments c join objects o on c.object=o.id where o.project=?", project_id
	) or []
	for c in comments:
		for att in (attachment_list(c["id"], project_id, "comment") or []):
			attachment_delete(att["id"])  # attachment-ok: purge_project's, for a project being purged

# ============================================================================
# Person asset proxy (avatar, banner, favicon, style, information)
# ============================================================================

def asset_project(a):
	"""Resolve the routed project for a public asset route, or None to refuse.

	The access check takes an explicit user id because these routes are reached
	anonymously, and the owner test mirrors require_project: a subscriber holds
	no mochi.access rows for a remote project, so checking access there refuses
	every subscribed project outright."""
	project_id = resolve_project(a)
	if not project_id:
		return None
	project = get_project(project_id)
	if not project:
		return None
	if project["owner"] != 1:
		# A replica lives in the subscriber's own database, so a signed-in caller
		# reaching it is its holder. An anonymous request arrives through a hosted
		# domain, in the route owner's database, where it would otherwise see
		# every private project that user subscribes to.
		return project_id if a.user else None
	user_id = a.user.identity.id if a.user and a.user.identity else None
	if not check_project_access(user_id, project_id, "view"):
		return None
	return project_id

_PERSON_ASSETS = ("avatar", "banner", "favicon", "style", "information")

def action_comment_asset(a):
	asset = a.input("asset")
	if asset not in _PERSON_ASSETS:
		a.error.label(404, "errors.unknown_asset")
		return
	project_id = asset_project(a)
	if not project_id:
		a.error.label(403, "errors.access_denied")
		return
	# Bind the comment to the route project (via its object) so this can't
	# resolve a comment author in a project the URL doesn't name.
	row = mochi.db.row("select c.author from comments c join objects o on c.object=o.id where c.id=? and o.project=?", a.input("comment"), project_id)
	# attachment-ok: asset_project checks view access (a signed-in holder for a replica), and the comment is bound to the routed project
	return asset_serve(a, row["author"] if row else "", "people", asset)

def action_activity_asset(a):
	asset = a.input("asset")
	if asset not in _PERSON_ASSETS:
		a.error.label(404, "errors.unknown_asset")
		return
	project_id = asset_project(a)
	if not project_id:
		a.error.label(403, "errors.access_denied")
		return
	# Bind the activity to the route project (via its object).
	row = mochi.db.row("select a2.user from activity a2 join objects o on a2.object=o.id where a2.id=? and o.project=?", a.input("activity"), project_id)
	# attachment-ok: asset_project checks view access (a signed-in holder for a replica), and the activity is bound to the routed project
	return asset_serve(a, row["user"] if row else "", "people", asset)

def action_user_asset(a):
	asset = a.input("asset")
	if asset not in _PERSON_ASSETS:
		a.error.label(404, "errors.unknown_asset")
		return
	project_id = asset_project(a)
	if not project_id:
		a.error.label(403, "errors.access_denied")
		return
	# The subject must appear in the routed project; otherwise this public route
	# proxies an avatar or profile for any entity id a caller names.
	subject = a.input("user") or ""
	if not subject:
		a.error.label(404, "errors.unknown_asset")
		return
	# Membership only. activity.user and comments.author are both written
	# verbatim from an uploaded backup by action_data_import, so testing those
	# would let a design-access user seed any entity id and have this public
	# route proxy that entity's people assets.
	known = mochi.db.exists("select 1 from subscribers where project=? and id=?", project_id, subject)
	if not known:
		a.error.label(404, "errors.unknown_asset")
		return
	# attachment-ok: asset_project checks view access (a signed-in holder for a replica), and the subject must subscribe to the routed project
	return asset_serve(a, subject, "people", asset)

# ============================================================================
# Comment Actions
# ============================================================================

def action_comment_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	comments = object_comments(project_id, object_id, "", 0)
	count_row = mochi.db.row("select count(*) as count from comments where object=?", object_id)
	count = count_row["count"] if count_row else 0

	return {"data": {"comments": comments, "count": count}}

def action_comment_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	# The files arrive with the request, so they are saved where the comment is
	# made, against the id it is given.
	attach = lambda comment_id: attachment_save(a, comment_id, kind="comment") or []  # attachment-ok: called onto the comment do_comment_create (after check_project_access) or comment_submit creates
	params = {"object": a.input("object"), "parent": a.input("parent") or "", "content": a.input("content"), "mentions": mentions_input(a.input("mentions"))}
	if project["owner"] != 1:
		return respond(a, comment_submit(a.user, project_id, params, attach))

	if not check_project_access(a.user.identity.id, project_id, "comment"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_comment_create(project_id, project, params, a.user.identity.id, a.user.identity.name, attach))

# comment_submit(user, project_id, params, attach=None) -> the comment, or
# {"error", "code"}: a comment by user on an object of a project another server
# owns, saved here at once for the page and sent to the owner (comment/submit),
# which takes it in and fans it out (event_comment_submit). attach(comment_id),
# where given, saves the files that came with it and answers them. The comment
# action and the service event another app sends both run it.
def comment_submit(user, project_id, params, attach=None):
	object_id = params.get("object")
	parent = params.get("parent") or ""
	content = params.get("content")
	if type(content) != "string" or not content.strip():
		return {"error": "errors.content_is_required", "code": 400}
	if check_length(content, 50000):
		return {"error": "errors.content_too_long", "code": 400}
	if type(object_id) != "string" or not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		return {"error": "errors.object_not_found", "code": 404}
	if type(parent) != "string" or (parent and not mochi.db.exists("select 1 from comments where id=? and object=?", parent, object_id)):
		return {"error": "errors.parent_comment_not_found", "code": 404}
	comment_id = mochi.uid()
	now = mochi.time.now()
	user_id = user.identity.id
	comment_merge({"id": comment_id, "object": object_id, "parent": parent, "author": user_id, "name": user.identity.name, "content": content.strip(), "created": now, "edited": 0})
	attachments = attach(comment_id) if attach else []
	# Fire-and-forget to project owner with attachment metadata
	submit_data = {"id": comment_id, "object": object_id, "parent": parent,
		"content": content.strip(), "name": user.identity.name, "created": now}
	# The people the comment mentions, by id, where the client named them.
	mentions = mentions_input(params.get("mentions"))
	if mentions != None:
		submit_data["mentions"] = mentions
	if attachments:
		submit_data["attachments"] = attachments_meta(attachments, now)
	mochi.message.send(
		{"from": user_id, "to": project_id, "service": "projects", "event": "comment/submit"},
		submit_data
	)
	# Auto-watch commenter locally so subscriber gets notifications
	row_merge("watchers", ["object", "user"], {"object": object_id, "user": user_id, "created": now})
	return {
		"id": comment_id, "parent": parent,
		"author": user_id, "name": user.identity.name,
		"content": content.strip(), "created": now, "edited": 0,
		"children": [], "attachments": attachment_list(comment_id, project_id, "comment") or [],
	}

# attachments_meta(attachments, now) -> the metadata of saved attachments as a
# comment's or an object's event carries it.
def attachments_meta(attachments, now):
	return [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "rank": att.get("rank", 0), "created": att.get("created", now)} for att in attachments]

# The most attachments one comment edit may name for removal.
REMOVALS_MAXIMUM = 100

# removals_input(value) -> the attachment ids a comment edit's "remove" names,
# each once, from a JSON array or a list; [] where it names none, None where
# it is not a list at all.
def removals_input(value):
	if value == None or value == "":
		return []
	if type(value) == "string":
		value = json.decode(value, None)
	if type(value) not in ("list", "tuple") or len(value) > REMOVALS_MAXIMUM:
		return None
	removals = []
	for id in value:
		if type(id) != "string":
			return None
		if id not in removals:
			removals.append(id)
	return removals

# comment_attachment(comment_id, id) -> whether id names one of the comment's
# own attachments.
def comment_attachment(comment_id, id):
	if not attachment_identifier(id):
		return False
	row = attachment_row(id)
	return row != None and row.get("kind") == "comment" and row["object"] == comment_id

def action_comment_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "object": a.input("object"), "comment": a.input("comment"), "content": a.input("content")}
	# An edit names nobody new (notify_mentions tells only a comment's first
	# text), so the list its client sends is checked and carried, not used.
	mentions = mentions_input(a.input("mentions"))
	if mentions != None:
		params["mentions"] = mentions
	if params["content"] and check_length(params["content"], 50000):
		a.error.label(400, "errors.content_too_long")
		return
	# The comment's attachments the edit drops; the files it adds come with the
	# request, as a new comment's do.
	removals = removals_input(a.input("remove"))
	if removals == None:
		a.error.label(400, "errors.invalid_data")
		return
	if removals:
		params["remove"] = removals

	if project["owner"] != 1:
		return comment_update_submit(a, project_id, params)

	if not check_project_access(a.user.identity.id, project_id, "comment"):
		a.error.label(403, "errors.access_denied")
		return

	save = lambda comment_id: attachment_save(a, comment_id, kind="comment") or []  # attachment-ok: called by do_comment_update once the comment is bound to the project and the caller is its author
	return respond(a, do_comment_update(project_id, project, params, a.user.identity.id, save))

# comment_update_submit(a, project_id, params): a member's edit of their comment
# on a project another server owns. The edit is checked against the copy held
# here first, so the files the request brings go to the owner only for an edit
# it can take: they are saved here and pushed to the owner (as an upload onto an
# object is), then the edit is forwarded.
def comment_update_submit(a, project_id, params):
	object_id = params.get("object")
	comment_id = params.get("comment")
	content = params.get("content")
	removals = params.get("remove") or []
	comment = mochi.db.row("select c.author from comments c join objects o on c.object=o.id where c.id=? and c.object=? and o.project=?", comment_id, object_id, project_id) if comment_id and object_id else None
	if not comment:
		a.error.label(404, "errors.comment_not_found")
		return
	if comment["author"] != a.user.identity.id:
		a.error.label(403, "errors.cannot_edit_others_comment")
		return
	if type(content) != "string" or not content.strip():
		a.error.label(400, "errors.content_is_required")
		return
	for id in removals:
		if not comment_attachment(comment_id, id):
			a.error.label(404, "errors.attachment_not_found")
			return
	uploads = attachment_save(a, comment_id, kind="comment") or []  # attachment-ok: the caller's own comment on their replica; the owner gates the push below on the comment's author and the save is unwound if it refuses
	if uploads and not attachment_push(project_id, comment_id, uploads, a.user.identity.id):
		for att in uploads:
			attachment_delete(att["id"])  # attachment-ok: this request's own uploads, unwound
		a.error.label(502, "errors.could_not_reach_project_owner")
		return
	# The owner's comment/update brings the copy here to the edit, as it
	# always has for the text.
	result = forward_to_owner(a, project_id, "comment/update", params)
	if result == None:
		for att in uploads:
			attachment_delete(att["id"])  # attachment-ok: this request's own uploads, unwound
	return result

def action_comment_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	object_id = a.input("object")
	comment_id = a.input("comment")

	if project["owner"] != 1:
		result = forward_to_owner(a, project_id, "comment/delete", {
			"project": project_id, "object": object_id,
			"comment": comment_id,
		}, handled=["errors.comment_not_found"])
		if result and result.get("error") == "errors.comment_not_found":
			# The owner has no such comment. A local copy by this user is a phantom - an
			# optimistic write that never reached the owner - so delete it locally
			# (#466): one on an object of this project, not of another of this
			# user's.
			comment = mochi.db.row("select * from comments where id=? and object=?", comment_id, object_id)
			if comment and comment["author"] == a.user.identity.id and object_bound(project_id, object_id):
				delete_comment_tree(comment_id, project_id)
				return {"data": {"success": True}}
			a.error.label(404, "errors.comment_not_found")
			return
		return result

	if not check_project_access(a.user.identity.id, project_id, "comment"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_comment_delete(project_id, project, {"object": object_id, "comment": comment_id}, a.user.identity.id))

# ============================================================================
# Attachment Actions
# ============================================================================

# Attachment routes. attachment_serve does no access check of its own, so this
# handler is the gate: require_project for view access, and the attachment must
# belong to an object or comment in this project.
def action_attachment(a):
	serve_attachment(a, "")

def action_attachment_thumbnail(a):
	serve_attachment(a, "thumbnail")

def action_attachment_preview(a):
	serve_attachment(a, "preview")

def serve_attachment(a, variant):
	project_id, project = require_project(a, "view")
	if not project_id:
		return
	attachment = a.input("id")

	# The binding runs for subscribed projects too: a replica whose access was
	# revoked keeps a locally cached copy, so "the owner enforces on pull" is not
	# enough.
	def in_project(object, kind):
		return container_in_project(object, kind, project_id)

	# The owner adopts legacy remote-provenance rows on first serve, taking
	# the bytes in so the project's canonical host serves its own file from
	# then on; subscribers keep pulling to cache.
	attachment_serve(a, attachment, project_id, variant=variant, member=in_project,
		adopt=project.get("owner") == 1)

# P2P byte-pull responder. A subscriber stores an object's attachment metadata
# (entity = the project), then pulls the bytes from the owner here on demand.
# The project is the addressed entity; the requester must hold view access, and
# the attachment must bind to an object or comment in that project.
def event_attachment_fetch(e):
	# `to` is routing only - the entity the puller dialled to reach these
	# bytes. For a subscriber-held upload that is this user's own identity,
	# not a project, so the container comes from the requested row: the
	# attachment's object or comment, as its kind says, resolved to the project
	# it belongs to here.
	id = e.content("id")
	project_id = ""
	if attachment_identifier(id):
		row = attachment_row(id)
		if row:
			if row.get("kind") == "comment":
				owner = mochi.db.row("select o.project from comments c join objects o on o.id=c.object where c.id=?", row["object"])
			else:
				owner = mochi.db.row("select project from objects where id=?", row["object"])
			if owner:
				project_id = owner["project"]

	def in_project(object, kind):
		return container_in_project(object, kind, project_id)

	# The project's own entity may always fetch bytes bound to it - that is
	# the owner taking a subscriber's upload in (attachment_accept / adopt).
	attachment_respond(e, project_id,
		lambda sender, container: sender == container or check_project_access(sender, container, "view"),
		member=in_project)

# Attachment pushed by a subscriber: the bytes arrive with the metadata, are
# stored as our own, and the metadata fans out. A metadata-only submission
# left the owner holding references it could not reliably serve.
def event_attachment_push(e):
	project_id = e.header("to")
	mochi.log.debug("attachment/push: to=%s from=%s object=%s id=%s", project_id, e.header("from"), e.content("object"), e.content("id"))
	project = mochi.db.row("select * from projects where id=? and owner=1", project_id)
	if not project:
		e.write({"status": "404"})
		return
	sender = e.header("from")
	object_id = e.content("object")
	if not sender:
		e.write({"status": "403"})
		return
	if type(object_id) != "string" or not object_id:
		e.write({"status": "400"})
		return
	# Files a member adds to their own comment as they edit it
	# (comment_update_submit): its author's, who may still comment. They are
	# kept, not announced: the edit forwarded after them names them.
	comment = mochi.db.row("select c.object, c.author from comments c join objects o on c.object=o.id where c.id=? and o.project=?", object_id, project_id)
	if comment:
		if sender != comment["author"] or not check_project_access(sender, project_id, "comment"):
			e.write({"status": "403"})
			return
		attachment_push_receive(e, object_id, creator=sender, kind="comment")
		return
	if not check_project_access(sender, project_id, "write"):
		e.write({"status": "403"})
		return
	if not mochi.db.row("select id from objects where id=? and project=?", object_id, project_id):
		e.write({"status": "404"})
		return
	# Only what this stream recorded: a file held for its set's commit, or a
	# repeat of one already here, is not announced.
	attachments = attachment_push_receive(e, object_id, creator=sender)
	if not attachments:
		return
	now = mochi.time.now()
	object_set(object_id, {"updated": now})
	for attachment in attachments:
		log_activity(object_id, sender, "attached", "", "", attachment["name"])
	broadcast_event(project_id, "attachment/add", {
		"project": project_id, "object": object_id,
		"attachments": [{"id": attachment["id"], "name": attachment["name"], "size": attachment["size"], "content_type": attachment.get("type", ""), "rank": attachment.get("rank", 0), "created": attachment.get("created", now)} for attachment in attachments]
	}, exclude=sender)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "attachment/create", "project": project_id, "object": object_id})

def action_attachment_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	attachments = attachment_list(object_id, project_id) or []

	return {"data": {"attachments": attachments}}

def action_attachment_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	if project["owner"] != 1:
		row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
		if not row:
			a.error.label(404, "errors.object_not_found")
			return
		# Save locally
		attachments = attachment_save(a, object_id) or []  # attachment-ok: the caller's own replica; the owner gates the push below on write access and the save is unwound if it refuses
		if not attachments:
			a.error.label(400, "errors.file_is_required")
			return
		# The owner is canonical: the bytes go to it now, synchronously, and
		# the metadata fans out from there. A push that fails unwinds the
		# local save - an upload only this host can see is the broken state
		# this scheme exists to remove (#484).
		if not attachment_push(project_id, object_id, attachments, a.user.identity.id):
			for att in attachments:
				attachment_delete(att["id"])
			a.error.label(502, "errors.could_not_reach_project_owner")
			return
		return {"data": {"attachments": attachments}}

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	now = mochi.time.now()

	# Save uploaded files locally
	attachments = attachment_save(a, object_id) or []

	if not attachments:
		a.error.label(400, "errors.file_is_required")
		return

	object_set(object_id, {"updated": now})
	for att in attachments:
		log_activity(object_id, a.user.identity.id, "attached", "", "", att["name"])

	# Broadcast attachment metadata to subscribers
	broadcast_event(project_id, "attachment/add", {
		"project": project_id, "object": object_id,
		"attachments": [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "rank": att.get("rank", 0), "created": att.get("created", now)} for att in attachments]
	})

	return {"data": {"attachments": attachments}}

# Copies attachments of objects in this project onto an object, as Create does
# for a copy of an object. The ids arrive comma-separated.
def action_attachment_copy(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {
		"project": project_id, "object": a.input("object", ""),
		"attachments": [id for id in a.input("attachments", "").split(",") if id],
	}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "attachment/copy", params)

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_attachment_copy(project_id, project, params, a.user.identity.id))

def action_attachment_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "object": a.input("object"), "attachment": a.input("attachment")}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "attachment/delete", params)

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_attachment_delete(project_id, project, params, a.user.identity.id))

# ============================================================================
# Activity Actions
# ============================================================================

def action_activity_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select id, class from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	limit = safe_int(a.input("limit"), 100)
	offset = safe_int(a.input("offset"))
	if limit < 1 or limit > 500:
		limit = 100

	# Newest first; the id settles entries logged in the same second, so a
	# page boundary neither repeats nor skips one.
	rows = mochi.db.rows(
		"select id, user, action, field, oldvalue, newvalue, created from activity where object=? order by created desc, id desc limit ? offset ?",
		object_id, limit, offset
	) or []

	# Field and option ids are unique only within a class, so what an entry
	# names is looked up in the object's own class.
	lookup = {
		"project": project,
		"fields": {f["id"]: f for f in mochi.db.rows("select id, name, fieldtype from fields where project=? and class=?", project_id, row["class"]) or []},
		"options": {},
		"classes": {c["id"]: c["name"] for c in mochi.db.rows("select id, name from classes where project=?", project_id) or []},
		"titles": {},
		"names": {},
	}
	for o in mochi.db.rows("select field, id, name from options where project=? and class=?", project_id, row["class"]) or []:
		lookup["options"].setdefault(o["field"], {})[o["id"]] = o["name"]

	activities = []
	for row in rows:
		user = row["user"]
		if user not in lookup["names"]:
			lookup["names"][user] = person_name(user, project_id)
		activities.append({
			"id": row["id"],
			"user": user,
			"name": lookup["names"][user],
			"action": row["action"],
			"field": row["field"],
			"oldvalue": row["oldvalue"],
			"newvalue": row["newvalue"],
			"created": row["created"],
			"display": activity_display(row, lookup),
		})

	return {"data": {"activities": activities}}

# activity_display(entry, lookup) -> dict: what an activity entry names, as
# readable text: "field" the name of the field of the object's class it
# changed and "type" that field's type, "old" and "new" an option's name, a
# person's name, an object's title (a move's parents, a link's target, an
# object field) or a class's name (a change of class). A side is left out
# where the client formats the stored value by the field's type, or where it
# names nothing that still exists.
def activity_display(entry, lookup):
	display = {}
	action = entry["action"]
	field = entry["field"]
	sides = (("old", entry["oldvalue"]), ("new", entry["newvalue"]))
	fields = lookup["fields"]
	if action in ("moved", "linked"):
		for side, value in sides:
			title = activity_title(value, lookup)
			if title:
				display[side] = title
	elif action == "updated" and field == "class" and "class" not in fields:
		for side, value in sides:
			if value in lookup["classes"]:
				display[side] = lookup["classes"][value]
	elif field in fields:
		definition = fields[field]
		display["field"] = definition["name"]
		display["type"] = definition["fieldtype"]
		for side, value in sides:
			if not value:
				continue
			name = ""
			if definition["fieldtype"] == "enumerated":
				name = lookup["options"].get(field, {}).get(value, "")
			elif definition["fieldtype"] == "user":
				if value not in lookup["names"]:
					lookup["names"][value] = person_name(value, lookup["project"]["id"])
				name = lookup["names"][value]
			elif definition["fieldtype"] == "object":
				name = activity_title(value, lookup)
			if name:
				display[side] = name
	return display

# activity_title(id, lookup) -> string: an object's title, or its readable id
# when it has none; "" for an object this project does not hold.
def activity_title(id, lookup):
	if not id:
		return ""
	titles = lookup["titles"]
	if id not in titles:
		project = lookup["project"]
		row = mochi.db.row("select o.number as number, c.title as field from objects o left join classes c on c.project=o.project and c.id=o.class where o.id=? and o.project=?", id, project["id"])
		title = ""
		if row:
			if row["field"]:
				value = mochi.db.row("select value from \"values\" where object=? and field=?", id, row["field"])
				title = value["value"] if value else ""
			if not title:
				title = (project["prefix"] + "-" if project["prefix"] else "#") + str(row["number"])
		titles[id] = title
	return titles[id]

# ============================================================================
# Watcher Actions
# ============================================================================

def action_watcher_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	watchers = mochi.db.rows("select user, created from watchers where object=?", object_id) or []

	# Check if current user is watching
	watching = mochi.db.exists("select 1 from watchers where object=? and user=?", object_id, a.user.identity.id)

	return {"data": {"watchers": watchers, "watching": watching}}

def action_watcher_add(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	# Add current user as watcher
	now = mochi.time.now()
	row_merge("watchers", ["object", "user"], {"object": object_id, "user": a.user.identity.id, "created": now})

	return {"data": {"success": True, "watching": True}}

def action_watcher_remove(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	# Remove current user as watcher
	row_remove("watchers", "object=? and user=?", [object_id, a.user.identity.id])
	return {"data": {"success": True, "watching": False}}

# ============================================================================
# View Actions
# ============================================================================

def action_view_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "name": a.input("name")}
	for key in VIEW_ATTRIBUTES:
		params[key] = a.input(key) or ""
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "view/create", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_view_create(project_id, project, params))

def action_view_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "view": a.input("view")}
	for k in ["name"] + VIEW_ATTRIBUTES:
		if a.input(k) != None:
			params[k] = a.input(k)

	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "view/update", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_view_update(project_id, project, params))

def action_view_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "view/delete", {
			"project": project_id, "view": a.input("view"),
		})

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_view_delete(project_id, project, {"view": a.input("view")}))

def action_view_reorder(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "order": a.input("order") or ""}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "view/reorder", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_view_reorder(project_id, project, params))

# ============================================================================
# Type Actions
# ============================================================================

def action_class_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "class/create", {
			"project": project_id, "name": a.input("name"),
			"requests": a.input("requests") or "",
		})

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_class_create(project_id, project, {"name": a.input("name"), "requests": a.input("requests") or ""}))

def action_class_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		params = {"project": project_id, "class": a.input("class")}
		n = a.input("name")
		if n:
			params["name"] = n
		req = a.input("requests")
		if req:
			params["requests"] = req
		# Forwarded only when supplied, but "" is supplied - it is the title
		# picker's "None". Dropping it made clearing a title from a subscriber
		# a no-op.
		t = a.input("title")
		if t != None:
			params["title"] = t
		return forward_to_owner(a, project_id, "class/update", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	# a.input returns None for a field the client omitted and "" for the "None"
	# option in the title picker, so the two are told apart: "" clears the title.
	return respond(a, do_class_update(project_id, project, {"class": a.input("class"), "name": a.input("name"), "requests": a.input("requests"), "title": a.input("title")}))

def action_class_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "class": a.input("class")}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "class/delete", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_class_delete(project_id, project, params))

# ============================================================================
# Hierarchy Actions
# ============================================================================

def action_hierarchy_set(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "class": a.input("class"), "parents": a.input("parents")}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "hierarchy/set", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_hierarchy_set(project_id, project, params))

# hierarchy_parents(project_id, class_id) -> the parents the project holds for a
# class, read back after a hierarchy/set wrote them, so subscribers are sent
# what was stored rather than what was asked for.
def hierarchy_parents(project_id, class_id):
	return [row["parent"] for row in mochi.db.rows("select parent from hierarchy where project=? and class=?", project_id, class_id) or []]

# ============================================================================
# Field Actions
# ============================================================================

def action_field_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	class_id = a.input("class")
	if not class_id:
		a.error.label(400, "errors.class_id_required")
		return

	fields = mochi.db.rows(
		"select id, name, fieldtype, flags, multi, rank, min, max, pattern, minlength, maxlength, prefix, suffix, format, card, position, rows from fields where project=? and class=? order by rank",
		project_id, class_id
	) or []

	return {"data": {"fields": fields}}

def action_field_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {
		"project": project_id, "class": a.input("class"),
		"name": a.input("name"), "fieldtype": a.input("fieldtype") or "text",
		"flags": a.input("flags") or "", "multi": a.input("multi") or "0",
		"card": a.input("card") or "1", "rows": a.input("rows") or "1",
	}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "field/create", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_field_create(project_id, project, params))

def action_field_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "class": a.input("class"), "field": a.input("field")}
	for k in FIELD_ATTRIBUTES:
		if a.input(k) != None:
			params[k] = a.input(k)

	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "field/update", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_field_update(project_id, project, params))

def action_field_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "field/delete", {
			"project": project_id, "class": a.input("class"),
			"field": a.input("field"),
		})

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_field_delete(project_id, project, {"class": a.input("class"), "field": a.input("field")}))

def action_field_reorder(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "class": a.input("class"), "order": a.input("order") or ""}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "field/reorder", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_field_reorder(project_id, project, params))

# ============================================================================
# Option Actions
# ============================================================================

def action_option_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {
		"project": project_id, "class": a.input("class"),
		"field": a.input("field"), "name": a.input("name"),
		"colour": a.input("colour") or "#94a3b8",
		"icon": a.input("icon") or "",
	}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "option/create", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_option_create(project_id, project, params))

def action_option_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] != 1:
		params = {"project": project_id, "class": a.input("class"),
				  "field": a.input("field"), "option": a.input("option")}
		for k in ["name", "colour", "icon"]:
			if a.input(k) != None:
				params[k] = a.input(k)
		return forward_to_owner(a, project_id, "option/update", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_option_update(project_id, project, {"class": a.input("class"), "field": a.input("field"), "option": a.input("option"), "name": a.input("name"), "colour": a.input("colour"), "icon": a.input("icon")}))

def action_option_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "class": a.input("class"), "field": a.input("field"), "option": a.input("option")}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "option/delete", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_option_delete(project_id, project, params))

def action_option_reorder(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "class": a.input("class"), "field": a.input("field"), "order": a.input("order") or ""}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "option/reorder", params)

	if not check_project_access(a.user.identity.id, project_id, "design"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_option_reorder(project_id, project, params))

# ============================================================================
# Repositories Service Actions (for Pull Request integration)
# ============================================================================

def action_repositories_list(a):
	"""List repositories the user has access to via the repositories service."""

	result = mochi.service.call("repositories", "list")
	if result == None:
		return {"data": {"repositories": []}}
	return {"data": {"repositories": result or []}}

def action_repositories_branches(a):
	"""Get branches for a repository via the repositories service."""

	repo_id = a.input("repository")
	if not repo_id:
		a.error.label(400, "errors.repository_id_required")
		return

	# The repositories service answers for a repository wherever it is hosted:
	# from this server's store, or by asking the host as this user. None is no
	# answer, which a member without access gets too.
	# Core hands a Go slice over as a tuple, and the service answers the
	# branches core lists as they are, so either is a list of branches.
	result = mochi.service.call("repositories", "branches", {"repo": repo_id})
	return {"data": {"branches": list(result) if type(result) in ("list", "tuple") else []}}

def action_repositories_merge_check(a):
	"""Check if branches can be merged via the repositories service."""

	repo_id = a.input("repository")
	source = a.input("source")
	target = a.input("target")

	if not repo_id or not source or not target:
		a.error.label(400, "errors.repository_source_branch_and_target_branch_required")
		return

	result = repositories_call("merge/check", {
		"repo": repo_id,
		"source": source,
		"target": target
	})

	# A check that could not compare the branches is an error, not an answer
	# that they cannot be merged.
	if type(result) != "dict":
		a.error.label(502, "errors.repositories_service_unavailable")
		return
	if result.get("error"):
		return repositories_refusal(a, result)
	# Core answers mergeable, and can_merge beside it for one release; a core
	# before that answers can_merge alone. The client reads mergeable.
	answer = dict(result)
	answer["mergeable"] = answer.get("mergeable", answer.get("can_merge", False))
	answer.pop("can_merge", None)
	return {"data": answer}

# repositories_call(function, parameters) -> what the repositories service's
# function answers. Fault point "fail/repositories" names the functions
# (comma-separated) that answer nothing, as when no app provides the service.
def repositories_call(function, parameters):
	if function in development_list("fail/repositories"):
		return None
	return mochi.service.call("repositories", function, parameters)

# repositories_refusal(a, refusal): answer the action with why the repositories
# service would not compare or merge two branches: the refusal {"error", "code"}
# the service, core or the repository's host gave, under this app's own label
# for it where it has one, its status mapped as any far end's is
# (remote_answer).
def repositories_refusal(a, refusal):
	status, key, args = remote_answer(refusal, 409 if refusal.get("code") == None else 502)
	a.error.label(status, key, **args)

def action_repositories_diff(a):
	"""Get diff between branches via the repositories service."""

	repo_id = a.input("repository")
	base = a.input("base")
	head = a.input("head")

	if not repo_id or not base or not head:
		a.error.label(400, "errors.repository_base_and_head_required")
		return

	# From where head left base, as a merge would bring it: compared as they
	# stand, a target branch that moved on showed its new work in the request,
	# reversed, as deletions the request does not make.
	result = repositories_call("diff", {
		"repo": repo_id,
		"base": base,
		"head": head,
		"mode": "diverged"
	})

	if result == None:
		a.error.label(502, "errors.repositories_service_unavailable")
		return
	if type(result) == "dict" and result.get("error"):
		return repositories_refusal(a, result)
	return {"data": result}

def action_repositories_merge(a):
	"""Perform merge via the repositories service."""

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	repo_id = a.input("repository")
	source = a.input("source")
	target = a.input("target")
	method = a.input("method") or "merge"

	if not repo_id or not source or not target:
		a.error.label(400, "errors.repository_source_and_target_required")
		return
	message = a.input("message") or mochi.app.label("requests.merge.message", source=source, target=target)

	# The merge request the merge completes, recorded merged by this call. It
	# must be open and name the repository and branches merged, so no request
	# reads merged after a merge of other branches; a member's server judges
	# its replica's row, and the owner its own again on recording. Its status
	# needs project write, checked here before anything is merged where this
	# host owns the project; a member's owner checks it on recording.
	request_id = a.input("request") or ""
	if request_id:
		if project["owner"] == 1 and not check_project_access(a.user.identity.id, project_id, "write"):
			a.error.label(403, "errors.write_access_required_to_merge")
			return
		req = mochi.db.row("select r.status, r.repository, r.source, r.target from requests r join objects o on r.object=o.id where r.id=? and o.project=?", request_id, project_id)
		if not req:
			a.error.label(404, "errors.request_not_found")
			return
		if req["status"] != "open" or not request_names(req, repo_id, source, target):
			a.error.label(409, "errors.request_changed")
			return

	# A merge is authorized by the repository's own ACL (repository/<id> write),
	# not project access. The repositories service merges a repository this
	# server holds under core's git_can_write for this user, and asks the host of
	# any other to merge it as this user, whoever owns the project.
	result = mochi.service.call("repositories", "merge", {
		"repo": repo_id,
		"source": source,
		"target": target,
		"message": message,
		"method": method,
		"author": {"name": a.user.identity.name, "email": a.user.username},
	})
	if type(result) != "dict":
		a.error.label(502, "errors.repositories_service_unavailable")
		return
	if result.get("error"):
		return repositories_refusal(a, result)
	answer = dict(result)
	# "recorded" answers whether the request a merge names is now merged: True
	# once recorded, False where it is not (no merge done, or the owner not
	# answering yet), and absent only where no request was named.
	if request_id:
		answer["recorded"] = False
	if request_id and answer.get("success") == True:
		if project["owner"] == 1:
			request_merged(project_id, request_id)
			answer["recorded"] = True
		else:
			# The owner records it and tells its subscribers, this host among
			# them. One it could not reach is asked again from a scheduled
			# task, so the request reaches merged without the user.
			merge = {"repository": repo_id, "source": source, "target": target}
			problem = merged_record(a.user.identity.name, project_id, request_id, merge)
			if not problem:
				answer["recorded"] = True
			elif merged_retry(problem):
				mochi.schedule.after("schedule_merged", dict(merge, project=project_id, request=request_id, name=a.user.identity.name, attempt=1), development("merged/wait", MERGED_WAIT))
	return {"data": answer}

# request_names(req, repository, source, target) -> whether a merge request
# row names the repository and the branches a merge was asked for.
def request_names(req, repository, source, target):
	return req["repository"] == repository and req["source"] == source and req["target"] == target

# The seconds a member's server waits before asking a project's owner again to
# record a request merged, scaled by the square of the attempt, and the attempts
# it makes: about three and a half hours in all.
MERGED_WAIT = 60
MERGED_ATTEMPTS = 8

# merged_record(name, project_id, request_id, merge) -> None once the owner of a
# project this user is a member of recorded a request merged, as the merge that
# completes it asks (request/merged), else its refusal ({"error", "code"}).
# merge is the repository, source and target merged, which the owner compares
# with its own row of the request. name is the user's display name, which is
# all of the user a request to the owner carries. Fault point "fail/record":
# the owner does not answer.
def merged_record(name, project_id, request_id, merge):
	if development("fail/record", False):
		return {"error": "errors.could_not_reach_project_owner", "code": 502}
	recorded = owner_ask(name, project_id, "request/merged", dict(merge, project=project_id, request=request_id))
	return recorded if recorded.get("error") else None

# merged_retry(problem) -> whether a refusal to record a request merged is
# worth asking again: an owner out of reach may answer later, where one that
# answered with a refusal of its own (no access, no such request) will not.
def merged_retry(problem):
	return problem.get("code", 502) == 502

# schedule_merged(e): ask the owner again to record a request merged that a
# member's merge completed while the owner was out of reach (merged_record),
# until it does, refuses, the request reads merged here, or the attempts run
# out.
def schedule_merged(e):
	if e.source != "schedule":
		return
	project_id = e.data.get("project", "")
	request_id = e.data.get("request", "")
	attempt = number(e.data.get("attempt"), 0)
	if not mochi.text.valid(project_id, "entity") or not identifier(request_id) or attempt < 1:
		return
	if not mochi.db.exists("select 1 from projects where id=? and owner=0", project_id):
		return
	req = mochi.db.row("select r.repository, r.source, r.target from requests r join objects o on r.object=o.id where r.id=? and o.project=? and r.status!='merged'", request_id, project_id)
	if not req:
		return
	# The merge's repository and branches, as the action that merged them
	# scheduled this; one scheduled before they were carried takes the row's.
	merge = {key: text(e.data.get(key)) or req[key] for key in ["repository", "source", "target"]}
	problem = merged_record(text(e.data.get("name")), project_id, request_id, merge)
	if not problem or not merged_retry(problem) or attempt >= MERGED_ATTEMPTS:
		return
	mochi.schedule.after("schedule_merged", dict(merge, project=project_id, request=request_id, name=text(e.data.get("name")), attempt=attempt + 1), development("merged/wait", MERGED_WAIT) * (attempt + 1) * (attempt + 1))

# request_merged(project_id, request_id): record a merge request this host owns
# as merged and tell subscribers, as request/update does.
def request_merged(project_id, request_id):
	row_set("requests", "id=?", [request_id], {"status": "merged", "updated": mochi.time.now()})
	req = mochi.db.row("select " + REQUEST_COLUMNS + " from requests where id=?", request_id)
	broadcast_event(project_id, "request/update", {"project": project_id, "request": req})

# Search for projects in the directory
def action_search(a):

	search = a.input("search")
	if not search:
		a.error.label(400, "errors.no_search_entered")
		return
	if len(search) > 500:
		a.error.label(400, "errors.search_query_too_long")
		return

	results = []

	# Check if search term is an entity ID (49-51 word characters)
	if mochi.text.valid(search, "entity"):
		entry = mochi.directory.get(search)
		if entry and entry.get("class") == "project":
			results.append(entry)

	# Check if search term is a fingerprint (9 alphanumeric, with or without hyphens)
	fingerprint = search.replace("-", "")
	if mochi.text.valid(fingerprint, "fingerprint"):
		matches = mochi.directory.search("project", "", False, fingerprint=fingerprint)
		for entry in matches:
			found = False
			for r in results:
				if r.get("id") == entry.get("id"):
					found = True
					break
			if not found:
				results.append(entry)

	# Check if search term is a URL (e.g., https://example.com/projects/ENTITY_ID)
	if search.startswith("http://") or search.startswith("https://"):
		url = search
		if "/projects/" in url:
			parts = url.split("/projects/", 1)
			server = parts[0]
			project_path = parts[1]
			# Handle query parameter format: ?project=ENTITY_ID
			if project_path.startswith("?project="):
				project_id = project_path[9:]
				if "&" in project_id:
					project_id = project_id.split("&")[0]
				if "#" in project_id:
					project_id = project_id.split("#")[0]
			else:
				# Path format: /projects/ENTITY_ID or /projects/ENTITY_ID/...
				project_id = project_path.split("/")[0] if "/" in project_path else project_path
				if "?" in project_id:
					project_id = project_id.split("?")[0]
				if "#" in project_id:
					project_id = project_id.split("#")[0]

			if mochi.text.valid(project_id, "entity"):
				entry = mochi.directory.get(project_id)
				if entry and entry.get("class") == "project":
					# Avoid duplicates
					found = False
					for r in results:
						if r.get("id") == entry.get("id"):
							found = True
							break
					if not found:
						results.append(entry)
				elif not results:
					# Not in directory — probe remote server via P2P
					peer = mochi.remote.peer(server)
					if peer:
						response = remote_dict(mochi.remote.request(project_id, "projects", "information", {"project": project_id}, peer))
						if response and not response.get("error"):
							results.append({
								"id": response.get("id", project_id),
								"name": response.get("name", ""),
								"fingerprint": response.get("fingerprint", ""),
								"class": "project",
								"location": server,
							})

			# Try as fingerprint — check local directory first, then probe remote
			elif mochi.text.valid(project_id, "fingerprint"):
				for entry in mochi.directory.search("project", "", False, fingerprint=project_id):
					found = False
					for r in results:
						if r.get("id") == entry.get("id"):
							found = True
							break
					if not found:
						results.append(entry)
					break
				if not results:
					# Not in directory — probe remote server via P2P
					peer = mochi.remote.peer(server)
					if peer:
						response = remote_dict(mochi.remote.request(project_id, "projects", "information", {"project": project_id}, peer))
						if response and not response.get("error"):
							results.append({
								"id": response.get("id", project_id),
								"name": response.get("name", ""),
								"fingerprint": response.get("fingerprint", ""),
								"class": "project",
								"location": server,
							})

	# Also search by name
	name_results = mochi.directory.search("project", search, False)
	for entry in name_results:
		# Avoid duplicates
		found = False
		for r in results:
			if r.get("id") == entry.get("id"):
				found = True
				break
		if not found:
			results.append(entry)

	return {"data": results}

# ============================================================================
# User/Group Proxy Actions (proxy to people app)
# ============================================================================

def action_users_search(a):
	query = a.input("search", "")
	results = mochi.service.call("people", "users/search", query)
	return {"data": {"results": results}}

def action_groups(a):
	groups = mochi.service.call("people", "groups/list")
	return {"data": {"groups": groups}}

# ============================================================================
# Remote Projects (Subscribe)
# ============================================================================

# Probe a remote project by URL without subscribing: a mochi://<peer>/<project>
# share link or a project's web address, answered with what its owner's
# information event says of it, for the signed-in user who pasted it.
def action_probe(a):

	url = a.input("url")
	if not url:
		a.error.label(400, "errors.no_url_provided")
		return

	# mochi://<peer>/<entity> - a share link pins the owner's peer directly,
	# so a private project (never directory-listed) resolves without a hostname.
	if url.startswith("mochi://"):
		rest = url[len("mochi://"):]
		if "/" not in rest:
			a.error.label(400, "errors.invalid_data")
			return
		link_peer, path = rest.split("/", 1)
		link_project = path.split("/")[0]
		if not link_peer or not mochi.text.valid(link_project, "entity"):
			a.error.label(400, "errors.invalid_data")
			return
		response = remote_dict(mochi.remote.request(link_project, "projects", "information", {"project": link_project}, link_peer))
		if not response or response.get("error"):
			remote_error(a, response, 404)
			return
		return {"data": {
			"id": link_project,
			"name": response.get("name", ""),
			"description": response.get("description", ""),
			"fingerprint": response.get("fingerprint", ""),
			"class": "project",
			"peer": link_peer,  # subscribe pins the same peer for its initial sync
			"remote": True
		}}

	# Parse URL to extract server and project ID
	# Expected formats:
	#   https://example.com/projects/ENTITY_ID
	#   http://example.com/projects/ENTITY_ID
	#   example.com/projects/ENTITY_ID
	server = ""
	project_id = ""
	protocol = "https://"

	# Extract and preserve protocol prefix
	if url.startswith("https://"):
		protocol = "https://"
		url = url[8:]
	elif url.startswith("http://"):
		protocol = "http://"
		url = url[7:]

	# Split by /projects/ to get server and project ID
	if "/projects/" in url:
		parts = url.split("/projects/", 1)
		server = protocol + parts[0]
		# Project ID is everything after /projects/ up to next / or end
		project_path = parts[1]
		if "/" in project_path:
			project_id = project_path.split("/")[0]
		else:
			project_id = project_path
	else:
		a.error.label(400, "errors.invalid_url_format_expected_https_server_projects_project_id")
		return

	if not server or server == protocol:
		a.error.label(400, "errors.invalid_url")
		return

	if not project_id or (not mochi.text.valid(project_id, "entity") and not mochi.text.valid(project_id, "fingerprint")):
		a.error.label(400, "errors.could_not_extract_valid_project_id_from_url")
		return

	peer = mochi.remote.peer(server)
	if not peer:
		a.error.label(502, "errors.unable_to_connect_to_server")
		return
	response = remote_dict(mochi.remote.request(project_id, "projects", "information", {"project": project_id}, peer))
	if not response or response.get("error"):
		remote_error(a, response, 404)
		return

	return {"data": {
		"id": response.get("id", project_id),
		"name": response.get("name", ""),
		"description": response.get("description", ""),
		"fingerprint": response.get("fingerprint", ""),
		"class": "project",
		"server": server,
		"remote": True
	}}

# Get recommended projects from the recommendations service
def action_recommendations(a):

	# Get user's existing project IDs
	existing_ids = set()
	rows = mochi.db.rows("select id from projects")
	for row in rows or []:
		existing_ids.add(row["id"])

	# Recommendations from the service, cached for an hour
	items = recommendation_list("project", user_language())
	if items == None:
		return {"data": {"projects": []}}

	recommendations = []

	# Get the server location from the recommendations entity so subscribers can reach the projects
	rec_dir = mochi.directory.get(recommendation_entity)
	rec_server = ""
	if rec_dir:
		rec_server = rec_dir.get("location", "")

	for item in items:
		entity_id = item.get("entity", "")
		if entity_id and entity_id not in existing_ids:
			recommendations.append({
				"id": entity_id,
				"name": item.get("name", ""),
				"blurb": item.get("blurb", ""),
				"fingerprint": mochi.entity.fingerprint(entity_id),
				"server": rec_server,
			})

	return {"data": {"projects": recommendations}}

# Produce a mochi://<server-peer>/<project> share link for a project the
# caller owns. The link conveys location only - the subscriber still needs an
# explicit view grant (event_subscribe checks check_project_access) (#209).
def action_share(a): # projects_share
	project_id = a.input("project")
	if not mochi.text.valid(project_id, "entity"):
		a.error.label(400, "errors.invalid_data")
		return
	if not mochi.db.exists("select id from projects where id=? and owner=1", project_id):
		a.error.label(403, "errors.access_denied")
		return
	peer = mochi.server.id()
	return {"data": {"link": "mochi://" + peer + "/" + project_id, "peer": peer, "project": project_id}}

def action_subscribe(a):
	project_id = a.input("project")
	# The caller's own project needs no subscription.
	existing = mochi.db.row("select owner from projects where id=?", project_id) if mochi.text.valid(project_id, "entity") else None
	if existing and existing["owner"] == 1:
		a.error.label(400, "errors.you_own_this_project")
		return
	result = project_subscribe(a.user, project_id, a.input("server") or "", a.input("peer") or "")
	if result.get("error"):
		return respond(a, result)
	return {"data": {"fingerprint": result["fingerprint"]}}

# owner_peer(server) -> the peer serving the owner's server, or None. Fault
# point "fail/reach": the owner's server is out of reach.
def owner_peer(server):
	if development("fail/reach", False):
		return None
	return mochi.remote.peer(server)

# project_subscribe(user, project_id, server="", peer="") -> {"fingerprint",
# "subscribed"} or {"error", "code", "args"}: subscribe user to a project
# another server owns, idempotently; subscribed says the project was already
# held here. peer comes from a mochi://<peer>/<project> share link, server from
# a probed address; with neither the directory places the project. The
# subscribe action and the service event another app sends
# (event_app_subscribe) both run it.
def project_subscribe(user, project_id, server="", peer=""):
	started = mochi.time.now()
	if not mochi.text.valid(project_id, "entity"):
		return {"error": "errors.invalid_project_id", "code": 400}
	if mochi.db.exists("select 1 from projects where id=?", project_id):
		return {"fingerprint": mochi.entity.fingerprint(project_id) or "", "subscribed": True}

	pin = peer
	schema = None
	project_name = ""
	project_desc = ""
	project_prefix = "PROJ"
	if not peer and not server:
		# The directory places the project. An entry of another class - a
		# person, a feed - is no project to subscribe to.
		directory = mochi.directory.get(project_id)
		if directory == None or len(directory) == 0 or directory.get("class") != "project":
			return {"error": "errors.unable_to_find_project_in_directory", "code": 404}
		project_name = directory.get("name", "")
		server = directory.get("location", "")
	# Fetch the information and the first part of the schema from the owner,
	# so the page has them before the client navigates. A listing grants
	# nothing, so an owner that refuses, or cannot be reached, leaves no
	# replica that never fills.
	if peer or server:
		if not peer:
			peer = owner_peer(server)
		if not peer:
			return {"error": "errors.unable_to_connect_to_server", "code": 502}
		response = remote_dict(mochi.remote.request(project_id, "projects", "information", {"project": project_id}, peer))
		if not response or response.get("error"):
			return remote_refusal(response, 404)
		project_name = response.get("name", project_name)
		project_desc = response.get("description", "")
		project_prefix = response.get("prefix", "PROJ")
		schema = schema_fetch(project_id, peer, SCHEMA_START)

	now = mochi.time.now()
	fp = mochi.entity.fingerprint(project_id) or ""

	# populated=0: the board shows a loading state until the schema pull below
	# reaches its last part, or every chunk of the owner's sync/batch has landed
	# (event_sync_batch), whichever is first.
	row_merge("projects", ["id"], {"id": project_id, "name": project_name, "description": project_desc, "prefix": project_prefix, "owner": 0, "server": ("p2p/" + pin) if pin else (server or ""), "fingerprint": fp, "created": now, "updated": now, "populated": 0})

	# Send P2P subscribe message to project owner. A private project is not in
	# the directory, so when the subscription came via a share link, pin that
	# peer - here and, as the stored "p2p/<peer>" server, for every later
	# resync, re-subscribe and unsubscribe (see registration_send). It goes
	# before the schema is applied, so a pull that stops short still leaves a
	# subscription the owner's sync batch fills.
	if peer:
		mochi.message.send.peer(peer, p2p_headers(user.identity.id, project_id, "subscribe"), {"name": user.identity.name})
	else:
		mochi.message.send(p2p_headers(user.identity.id, project_id, "subscribe"), {"name": user.identity.name})
	mochi.broadcast.touch(project_id)

	# Apply the first part so the project page has content at once, and leave
	# the rest to a continuation straight away (a budget of 0): the client
	# that asked waits at most 30 seconds, and each further part may take that
	# long. The board shows its loading state until the last part lands.
	if schema and not schema.get("error"):
		pull = schema_begin(project_id, False)
		schema_claim(project_id, pull)
		insert_schema(project_id, schema, peer, started, None, 0, 0, pull)
	else:
		subscribe_pull(project_id)

	return {"fingerprint": fp, "subscribed": False}

# subscribe_pull(project_id): a new replica whose first part could not be read
# at once pulls the project itself shortly after (schedule_resync) rather than
# wait on the owner's sync batch, which an owner holds back from a member it
# sent one to within snapshot_seconds (event_subscribe).
def subscribe_pull(project_id):
	resync_defer(project_id, False, development("schema/late", SCHEMA_LATE))

# Unsubscribe from a remote project
def action_unsubscribe(a):
	user_id = a.user.identity.id

	project_id = a.input("project")
	if not mochi.text.valid(project_id, "entity") and not mochi.text.valid(project_id, "fingerprint"):
		a.error.label(400, "errors.invalid_project_id")
		return

	# Look up by ID or fingerprint
	project = mochi.db.row("select * from projects where id=?", project_id)
	if not project:
		project = mochi.db.row("select * from projects where fingerprint=?", project_id)
		if project:
			project_id = project["id"]

	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	if project["owner"] == 1:
		a.error.label(400, "errors.you_own_this_project")
		return

	# Delete all local data for this remote project — physical purge, so a
	# later re-subscribe imports cleanly (see purge_project, which also clears
	# the attachments, object and comment alike).
	purge_project(project_id)
	# Send P2P unsubscribe message
	registration_send(project["server"], p2p_headers(user_id, project_id, "unsubscribe"), {})

	return {"data": {"success": True}}

# ============================================================================
# P2P Events
# ============================================================================

# Handle project info request from a remote server
def event_information(e):
	project_id = e.header("to")

	entity = mochi.entity.info(project_id)
	if not entity or entity.get("class") != "project":
		e.stream.write({"error": "errors.project_not_found"})
		return

	project = mochi.db.row("select * from projects where id=?", project_id)
	if not project:
		e.stream.write({"error": "errors.project_not_found"})
		return

	requester = e.header("from")
	if project["owner"] == 1 and not check_project_access(requester, project_id, "view"):
		e.stream.write({"error": "errors.access_denied"})
		return

	e.stream.write({
		"id": entity["id"],
		"name": project["name"],
		"description": project["description"],
		"prefix": project["prefix"],
		"fingerprint": entity.get("fingerprint", mochi.entity.fingerprint(project_id)),
	})

# attachments_many(ids, project_id, kind) -> {id: [attachment]}:
# attachment_list_many over any number of ids, all things of that kind, chunked
# to stay under SQLite's parameter cap.
def attachments_many(ids, project_id, kind="object"):
	result = {}
	for start in range(0, len(ids), IN_CHUNK):
		result.update(attachment_list_many(ids[start:start + IN_CHUNK], project_id, kind))
	return result

# design_dump(project_id) -> dict: the design tables of one project in the flat
# shape event_schema streams and design_merge applies - classes, fields,
# options, hierarchy as {class, parents} rows, views with comma-joined field
# and class lists. Six queries, whatever the size of the design.
def design_dump(project_id):
	classes = mochi.db.rows("select id, name, rank, requests, title from classes where project=? order by rank", project_id) or []
	fields = mochi.db.rows("select " + ", ".join(FIELD_COLUMNS) + " from fields where project=? order by class, rank", project_id) or []
	options = mochi.db.rows("select class, field, id, name, colour, icon, rank from options where project=? order by class, field, rank", project_id) or []
	hierarchy = []
	hierarchy_map = {}
	for h in mochi.db.rows("select class, parent from hierarchy where project=?", project_id) or []:
		hierarchy_map.setdefault(h["class"], []).append(h["parent"])
	for cls, parents in hierarchy_map.items():
		hierarchy.append({"class": cls, "parents": parents})
	return {"classes": classes, "fields": fields, "options": options, "hierarchy": hierarchy, "views": views_dump(project_id)}

# views_dump(project_id, view_id=None) -> the project's views, or the one view
# view_id names, in design_dump's shape: each row with its rank and its field
# and class lists comma-joined.
def views_dump(project_id, view_id=None):
	if view_id == None:
		views = mochi.db.rows("select id, name, viewtype, filter, columns, rows, sort, direction, rank, border, show from views where project=? order by rank, id", project_id) or []
		fields = mochi.db.rows("select view, field from view_fields where project=? order by rank", project_id) or []
		classes = mochi.db.rows("select vc.view as view, vc.class as class from view_classes vc join classes c on c.project=vc.project and c.id=vc.class where vc.project=?", project_id) or []
	else:
		views = mochi.db.rows("select id, name, viewtype, filter, columns, rows, sort, direction, rank, border, show from views where project=? and id=?", project_id, view_id) or []
		fields = mochi.db.rows("select view, field from view_fields where project=? and view=? order by rank", project_id, view_id) or []
		classes = mochi.db.rows("select vc.view as view, vc.class as class from view_classes vc join classes c on c.project=vc.project and c.id=vc.class where vc.project=? and vc.view=?", project_id, view_id) or []
	vf_map = {}
	for vf in fields:
		vf_map.setdefault(vf["view"], []).append(vf["field"])
	vc_map = {}
	for vc in classes:
		vc_map.setdefault(vc["view"], []).append(vc["class"])
	for v in views:
		v["fields"] = ",".join(vf_map.get(v["id"], []))
		v["classes"] = ",".join(vc_map.get(v["id"], []))
	return views

# view_payload(project_id, view_id) -> the view/create and view/update broadcast:
# the view as design_dump gives it, with its project, so the live event and a
# resync cannot differ. None when the project holds no such view.
def view_payload(project_id, view_id):
	views = views_dump(project_id, view_id)
	if not views:
		return None
	payload = dict(views[0])
	payload["project"] = project_id
	return payload

# project_dump(project_id) -> dict: the design plus every object with its
# values, comments (each with attachments), activity and attachments, and the
# links. Values, comments, activity and attachments are fetched for all objects
# at once through rows_in, so the cost is a fixed handful of queries rather
# than five per object. event_schema streams this to a resyncing subscriber;
# send_project_data reshapes it into the sync/batch form.
def project_dump(project_id):
	dump = design_dump(project_id)
	objects = mochi.db.rows("select id, class, number, parent, rank, created, updated, version from objects where project=?", project_id) or []
	ids = [obj["id"] for obj in objects]
	values_map = {}
	comments_map = {}
	activity_map = {}
	comment_ids = []
	if ids:
		for v in rows_in("select object, field, value from \"values\" where object in (", ids, ")"):
			values_map.setdefault(v["object"], {})[v["field"]] = v["value"]
		for c in rows_in("select object, id, parent, author, name, content, created, edited from comments where object in (", ids, ") order by created"):
			comments_map.setdefault(c["object"], []).append(c)
			comment_ids.append(c["id"])
		for act in rows_in("select object, id, user, action, field, oldvalue, newvalue, created from activity where object in (", ids, ") order by created"):
			activity_map.setdefault(act["object"], []).append(act)
	attachments = attachments_many(ids, project_id)
	comment_attachments = attachments_many(comment_ids, project_id, "comment")
	for obj in objects:
		if obj["id"] in values_map:
			obj["values"] = values_map[obj["id"]]
		if obj["id"] in comments_map:
			for c in comments_map[obj["id"]]:
				c_atts = comment_attachments.get(c["id"])
				if c_atts:
					c["attachments"] = c_atts
			obj["comments"] = comments_map[obj["id"]]
		if obj["id"] in activity_map:
			obj["activity"] = activity_map[obj["id"]]
		obj_atts = attachments.get(obj["id"])
		if obj_atts:
			obj["attachments"] = obj_atts
	dump["objects"] = objects
	dump["links"] = mochi.db.rows("select l.source, l.target, l.linktype from links l join objects o on l.source = o.id where o.project=?", project_id) or []
	dump["members"] = members_dump(project_id)
	dump["requests"] = mochi.db.rows("select " + SCHEMA_SPECS["requests"]["columns"] + " from " + SCHEMA_SPECS["requests"]["source"], project_id) or []
	return dump

# members_dump(project_id) -> the project's roster, {id, name} each, the owner's
# own row among them: what a replica holds as its subscribers, so its people
# list, owner name and member avatars read what the owner's do. Every member
# with view access is sent it.
def members_dump(project_id):
	return mochi.db.rows("select id, name from subscribers where project=? order by id", project_id) or []

# Core decodes at most 10,000 elements in one array and 100 MB on one stream,
# each read within 30 seconds, so a large project's schema cannot travel as one
# reply. A request carrying `part` (a cursor) is answered with one bounded part:
# at most SCHEMA_ROWS rows and about SCHEMA_BYTES bytes, taken in key order from
# the flat lists in SCHEMA_LISTS, with `next` naming the cursor of the part
# after it. The last part carries no `next`. A request without `part` gets the
# whole schema in the nested shape, as owners before parts answered every one.
SCHEMA_ROWS = 1000
SCHEMA_BYTES = 8388608
SCHEMA_START = {"list": "classes", "after": []}
# The roster (members) and the merge requests (requests) go last, after the
# objects they hang on: a replica from before either reads the parts before
# and ignores the list.
SCHEMA_LISTS = ["classes", "fields", "options", "hierarchy", "views", "objects", "values", "comments", "activity", "attachments", "links", "members", "requests"]
# The most parts one pull follows, across its continuations. Core allows an
# app 600 remote calls a minute to one target.
SCHEMA_PARTS = 500
# The most bytes a cursor key holds. A row whose key is longer could not be
# resumed after, so the owner never pages one.
SCHEMA_KEY = 256
# The seconds a pull runs before it leaves the rest to a continuation, well
# under the time limit of the action or event it runs in.
SCHEMA_TIME = 60
# The seconds a pull that skipped late rows waits before it asks for a fresh
# one: past request_resync's 60-second throttle, so the fresh pull is not
# refused.
SCHEMA_LATE = 61
# The seconds the continuation of a pull that ran out of time waits before it
# takes the rest.
SCHEMA_WAIT = 0
# How many holdings rows one statement writes or strikes out.
SCHEMA_BATCH = 200

# development(name, default) -> value: what a test sets for name on a
# development server (mochi.development.value), so a flow can page a small
# project, stop a pull short or bound an import without rewriting this file:
# "schema/rows", "schema/parts", "schema/time", "schema/late" and
# "schema/wait" (SCHEMA_*), "resync/throttle" (RESYNC_THROTTLE),
# "ranks/spread" and "ranks/chunk" (RANK_*), "imports/maximum"
# (IMPORT_MAXIMUM), and the fault points described where they are read, each
# inert unless set. default everywhere else.
def development(name, default):
	return mochi.development.value(name, default)

# development_hold(name): wait the seconds a test sets for name before going
# on, so a flow holds a race open at that point; at once where none is set.
def development_hold(name):
	development_wait(development(name, 0))

# development_wait(seconds): go on once seconds have passed. Starlark has no
# sleep, so the clock is read until then.
def development_wait(seconds):
	if seconds <= 0:
		return
	until = mochi.time.now() + seconds
	for _ in range(100000000):
		if mochi.time.now() >= until:
			break

# development_list(name) -> the comma-separated names a test sets for name.
def development_list(name):
	return [item.strip() for item in development(name, "").split(",") if item.strip()]

# development_json(name) -> the JSON object a test sets for name, or {}.
def development_json(name):
	text = development(name, "")
	if not text:
		return {}
	value = json.decode(text, None)
	return value if type(value) == "dict" else {}

# change_time() -> the time the owner stamps a move or an update with: its
# clock's. Development values "clock/fixed" (a time it stands at) and
# "clock/ahead" (seconds it runs ahead) set the clock of a flow's owner.
def change_time():
	fixed = development("clock/fixed", 0)
	if fixed > 0:
		return fixed
	return mochi.time.now() + development("clock/ahead", 0)

# reparent_hold(): fault point "hold/reparent", the seconds a move or an
# update that puts an object under a parent waits before it takes its lock, so
# a flow changes the object between the action's read of it and the lock.
def reparent_hold():
	development_hold("hold/reparent")
# The lists of what a replica holds that a complete pull may prune
# (schema_holdings): the design's under held["design"], the rest at the top,
# each keyed as schema_named keys what a pull named.
SCHEMA_DESIGN = ["classes", "fields", "options", "hierarchy", "views", "view_fields", "view_classes"]
SCHEMA_HELD = ["objects", "comments", "values", "attachments", "links", "members", "requests"] + SCHEMA_DESIGN
# How many times in a row a continuation whose part went unanswered is tried
# again before the pull waits for the next resync.
SCHEMA_RETRIES = 3

# Each list: the columns a part sends, the rows it reads (bound to the project
# by `scope` parameters), the key it is ordered and resumed by, and what a row
# costs in bytes beyond a fixed allowance.
SCHEMA_SPECS = {
	"classes": {"columns": "id, name, rank, requests, title", "source": "classes where project=?", "scope": 1, "keys": ["id"], "size": "length(cast(name as blob)) + length(cast(title as blob)) + length(cast(requests as blob))"},
	"fields": {"columns": ", ".join(FIELD_COLUMNS), "source": "fields where project=?", "scope": 1, "keys": ["class", "id"], "size": "length(cast(name as blob)) + length(cast(flags as blob)) + length(cast(position as blob)) + length(cast(min as blob)) + length(cast(max as blob)) + length(cast(pattern as blob)) + length(cast(prefix as blob)) + length(cast(suffix as blob)) + length(cast(format as blob))"},
	"options": {"columns": "class, field, id, name, colour, icon, rank", "source": "options where project=?", "scope": 1, "keys": ["class", "field", "id"], "size": "length(cast(name as blob)) + length(cast(icon as blob))"},
	"hierarchy": {"columns": "class, parent", "source": "hierarchy where project=?", "scope": 1, "keys": ["class", "parent"], "size": "0"},
	"views": {"columns": "id, name, viewtype, filter, columns, rows, sort, direction, rank, border, show", "source": "views where project=?", "scope": 1, "keys": ["id"], "size": "length(cast(name as blob)) + length(cast(filter as blob)) + length(cast(columns as blob)) + length(cast(rows as blob)) + length(cast(sort as blob))"},
	"objects": {"columns": "id, class, number, parent, rank, created, updated, version", "source": "objects where project=?", "scope": 1, "keys": ["id"], "size": "0"},
	"values": {"columns": "v.object as object, v.field as field, v.value as value, o.version as version", "source": "\"values\" v join objects o on o.id=v.object where o.project=?", "scope": 1, "keys": ["v.object", "v.field"], "size": "length(cast(v.value as blob))"},
	"comments": {"columns": "c.object as object, c.id as id, c.parent as parent, c.author as author, c.name as name, c.content as content, c.created as created, c.edited as edited", "source": "comments c join objects o on o.id=c.object where o.project=?", "scope": 1, "keys": ["c.id"], "size": "length(cast(c.content as blob)) + length(cast(c.name as blob))"},
	"activity": {"columns": "a.object as object, a.id as id, a.user as user, a.action as action, a.field as field, a.oldvalue as oldvalue, a.newvalue as newvalue, a.created as created", "source": "activity a join objects o on o.id=a.object where o.project=?", "scope": 1, "keys": ["a.id"], "size": "length(cast(a.oldvalue as blob)) + length(cast(a.newvalue as blob))"},
	"attachments": {"columns": "*", "source": "attachments where ((kind='object' and object in (select id from objects where project=?)) or (kind='comment' and object in (select c.id from comments c join objects o on o.id=c.object where o.project=?)))", "scope": 2, "keys": ["id"], "size": "960"},
	"links": {"columns": "l.source as source, l.target as target, l.linktype as linktype", "source": "links l join objects o on o.id=l.source where o.project=?", "scope": 1, "keys": ["l.source", "l.target", "l.linktype"], "size": "0"},
	"members": {"columns": "id, name", "source": "subscribers where project=?", "scope": 1, "keys": ["id"], "size": "length(cast(name as blob))"},
	"requests": {"columns": "r.id as id, r.object as object, r.type as type, r.repository as repository, r.source as source, r.target as target, r.status as status, r.title as title, r.description as description, r.draft as draft, r.created as created, r.updated as updated, r.name as name", "source": "requests r join objects o on o.id=r.object where o.project=?", "scope": 1, "keys": ["r.id"], "size": "length(cast(r.title as blob)) + length(cast(r.description as blob)) + length(cast(r.repository as blob)) + length(cast(r.source as blob)) + length(cast(r.target as blob)) + length(cast(r.name as blob))"},
}

# schema_cursor(value) -> bool: whether value is a part cursor: the list the
# part starts in, and the key of the last row already sent from it (empty at the
# start of the list).
def schema_cursor(value):
	if type(value) != "dict" or len(value) != 2:
		return False
	if value.get("list") not in SCHEMA_LISTS:
		return False
	after = value.get("after")
	if type(after) not in ["list", "tuple"]:
		return False
	if after and len(after) != len(SCHEMA_SPECS[value["list"]]["keys"]):
		return False
	for key in after:
		if type(key) != "string" or len(key) > SCHEMA_KEY:
			return False
	return True

# schema_compare(keys, values, last) -> (condition, args): rows whose key sorts
# after values, or, with last, at or before them.
def schema_compare(keys, values, last=False):
	clauses = []
	args = []
	for index in range(len(keys)):
		terms = []
		for earlier in range(index):
			terms.append(keys[earlier] + "=?")
			args.append(values[earlier])
		final = index == len(keys) - 1
		terms.append(keys[index] + ("<=?" if last and final else ("<?" if last else ">?")))
		args.append(values[index])
		clauses.append("(" + " and ".join(terms) + ")")
	return "(" + " or ".join(clauses) + ")", args

# schema_window(sizes, budget) -> how many of sizes (rows in key order, each
# with its size in bytes) fit the part, charging them to the budget. The part's
# first row always fits, so a row larger than the byte budget travels alone.
def schema_window(sizes, budget):
	count = 0
	for row in sizes:
		if budget["rows"] <= 0:
			break
		if budget["taken"] > 0 and row["size"] > budget["bytes"]:
			break
		budget["rows"] -= 1
		budget["bytes"] -= row["size"]
		budget["taken"] += 1
		count += 1
	return count

# schema_list(project_id, name, after, budget) -> (rows, key): one list's share
# of a part, and the key to resume it from, or None when the list is done. The
# resume key is the last row sent, not the last row sized, so a row written
# between the two queries is never stepped over, and the list is done only when
# every row sized was sent. A row whose key a cursor cannot carry is never paged.
def schema_list(project_id, name, after, budget):
	if budget["rows"] <= 0:
		return [], list(after)
	spec = dict(SCHEMA_SPECS[name])
	scope = [project_id] * spec["scope"]
	# Fault point "fail/part" (schema_altered): with "omit" ({list: {column:
	# value}}), the list leaves out the rows holding that value, as one read
	# before they were made, or while they were removed, would; with "short"
	# (a list), each part of it sends one row fewer than it sized.
	altered = schema_altered()
	omitted = altered.get("omit", {}).get(name) if type(altered.get("omit")) == "dict" else None
	if type(omitted) == "dict":
		for column, value in omitted.items():
			if schema_column(column):
				spec["source"] += " and " + column + "!=?"
				scope.append(value)
	short = altered.get("short") == name
	names = [k.split(".")[-1] for k in spec["keys"]]
	beyond, beyond_args = ("1=1", []) if not after else schema_compare(spec["keys"], after)
	fits = " and ".join(["length(cast(" + k + " as blob))<=?" for k in spec["keys"]])
	fits_args = [SCHEMA_KEY] * len(spec["keys"])
	order = ", ".join(spec["keys"])
	selected = ", ".join([k + " as " + n for k, n in zip(spec["keys"], names)])
	sizes = mochi.db.rows("select " + selected + ", 64 + " + spec["size"] + " as size from " + spec["source"] + " and " + beyond + " and " + fits + " order by " + order + " limit ?", *(scope + beyond_args + fits_args + [budget["rows"] + 1])) or []
	count = schema_window(sizes, budget)
	rows = []
	if count:
		upto, upto_args = schema_compare(spec["keys"], [sizes[count - 1][n] for n in names], True)
		rows = list(mochi.db.rows("select " + spec["columns"] + " from " + spec["source"] + " and " + beyond + " and " + upto + " and " + fits + " order by " + order + " limit ?", *(scope + beyond_args + upto_args + fits_args + [count - 1 if short and count > 1 else count])) or [])
	if count >= len(sizes) and len(rows) >= count:
		last = None
	elif rows:
		last = [str(rows[-1][n]) for n in names]
	elif count:
		last = [str(sizes[count - 1][n]) for n in names]
	else:
		last = list(after)
	return schema_shape(project_id, name, rows), last

# schema_altered() -> how a test has the owner's parts differ from its true ones
# (the fault point "fail/part", a JSON object read where each key is used:
# "refuse", "add", "omit" and "short"), or {}.
def schema_altered():
	return development_json("fail/part")

# schema_column(name) -> whether name may stand as a column in a statement: a
# word, or a table's alias and a word.
def schema_column(name):
	if type(name) != "string" or not name or len(name) > 64:
		return False
	for character in name.elems():
		if not (character.isalnum() or character in "_."):
			return False
	return True

# schema_shape(project_id, name, rows) -> rows in the shape design_merge and
# schema_merge read: hierarchy as {class, parents}, views with their field and
# class lists, attachments as the library maps them.
def schema_shape(project_id, name, rows):
	if name == "hierarchy":
		return [{"class": r["class"], "parents": [r["parent"]]} for r in rows]
	if name == "views" and rows:
		ids = [v["id"] for v in rows]
		marks = ",".join(["?" for _ in ids])
		fields = {}
		for vf in mochi.db.rows("select view, field from view_fields where project=? and view in (" + marks + ") order by rank", project_id, *ids) or []:
			fields.setdefault(vf["view"], []).append(vf["field"])
		classes = {}
		for vc in mochi.db.rows("select vc.view as view, vc.class as class from view_classes vc join classes c on c.project=vc.project and c.id=vc.class where vc.project=? and vc.view in (" + marks + ")", project_id, *ids) or []:
			classes.setdefault(vc["view"], []).append(vc["class"])
		for v in rows:
			v["fields"] = ",".join(fields.get(v["id"], []))
			v["classes"] = ",".join(classes.get(v["id"], []))
		return rows
	if name == "attachments":
		prefix = mochi.app.url()
		return [attachment_map(row, prefix, project_id) for row in rows]
	return rows

# schema_part(project_id, cursor) -> (lists, next): one bounded part of the
# schema from cursor on, and the cursor of the part after it, or None after the
# last.
def schema_part(project_id, cursor):
	budget = {"rows": development("schema/rows", SCHEMA_ROWS), "bytes": SCHEMA_BYTES, "taken": 0}
	lists = {}
	for name in SCHEMA_LISTS:
		lists[name] = []
	after = list(cursor["after"])
	for name in SCHEMA_LISTS[SCHEMA_LISTS.index(cursor["list"]):]:
		rows, last = schema_list(project_id, name, after, budget)
		lists[name] = rows
		if last != None:
			return lists, {"list": name, "after": last}
		after = []
	return lists, None

# Return the full project schema (classes, fields, options, hierarchy, views)
def event_schema(e):
	project_id = e.header("to")
	# Development value "hold/part": the seconds the owner takes over a part.
	development_hold("hold/part")
	# A schema request is addressed to an entity, not vouched for by core, so
	# who asks and what they name are checked before the write lock below is
	# taken: a peer with no access must not queue among the owner's writers.
	if not mochi.db.exists("select 1 from projects where id=? and owner=1", project_id):
		e.stream.write({"error": "errors.project_not_found"})
		return
	requester = e.header("from")
	if not requester or not check_project_access(requester, project_id, "view"):
		e.stream.write({"error": "errors.access_denied"})
		return
	# A change's events go out before its transaction commits (events_commit),
	# so a pull one of them set going can arrive while it is still open. Taking
	# the write lock, which it holds until then, waits for it, so what is read
	# below holds the change.
	mochi.db.transaction().commit()
	# Include the project row's name/description/prefix: a directory rename via
	# mochi.entity.update fires no project/update, so only the resync carries it.
	project = mochi.db.row("select id, name, description, prefix from projects where id=? and owner=1", project_id)
	if not project:
		e.stream.write({"error": "errors.project_not_found"})
		return

	# Project row first so subscribers can reconcile metadata (name /
	# description / prefix) on resync without waiting for a project/update
	# broadcast that might never come. owner names the member of the roster
	# (the members list) who owns the project, so a replica names its owner.
	metadata = {
		"name": project.get("name", ""),
		"description": project.get("description", ""),
		"prefix": project.get("prefix", "PROJ"),
		"owner": get_owner_identity(project_id),
	}

	# One part of the schema. The gate above runs for every part, so a peer
	# that loses view access stops at its next part; the part echoes its
	# cursor, which tells the requester the reply is held to SCHEMA_ROWS.
	part = e.content("part")
	if part != None:
		if not schema_cursor(part):
			e.stream.write({"error": "errors.invalid_data"})
			return
		# Fault point "fail/part" (schema_altered): with "refuse", every part
		# after the first is refused, as an owner that turns the requester
		# away part way does; with "add", the first part carries those rows
		# too, as a hostile or broken owner's may.
		altered = schema_altered()
		first = part["list"] == SCHEMA_START["list"] and not part["after"]
		if altered.get("refuse") and not first:
			e.stream.write({"error": "errors.access_denied"})
			return
		lists, next = schema_part(project_id, part)
		reply = {"project": metadata, "part": part}
		reply.update(lists)
		if first and type(altered.get("add")) == "dict":
			for name, rows in altered["add"].items():
				reply[name] = list(reply.get(name) or []) + list(sequence(rows))
		if next:
			reply["next"] = next
		e.stream.write(reply)
		return

	dump = project_dump(project_id)
	e.stream.write({
		"project": metadata,
		"classes": dump["classes"],
		"fields": dump["fields"],
		"options": dump["options"],
		"hierarchy": dump["hierarchy"],
		"views": dump["views"],
		"objects": dump["objects"],
		"links": dump["links"],
		"members": dump["members"],
	})

# field_row(project_id, field) -> the row a field from the owner is written as,
# every column of FIELD_COLUMNS reduced to its type on the way in: the name and
# type as text, always present, and each other attribute only when present as
# text (FIELD_TEXT) or a whole number (FIELD_NUMBER), so a row without it
# leaves the replica's own and a new row takes the table's default. None for a
# field whose class or id is not a string.
def field_row(project_id, field):
	if type(field.get("class")) != "string" or type(field.get("id")) != "string":
		return None
	row = {"project": project_id, "class": field["class"], "id": field["id"], "name": "", "fieldtype": "text"}
	for name in FIELD_TEXT:
		value = field.get(name)
		if type(value) == "string" and len(value) <= 1000:
			row[name] = value
	for name in FIELD_NUMBER:
		value = field.get(name)
		if type(value) == "float" and value >= 0 and value < 1000000000 and value == int(value):
			value = int(value)
		if type(value) == "int" and value >= 0 and value < 1000000000:
			row[name] = value
	return row

# field_write(project_id, row, guard=None) -> whether it wrote a field row
# (field_row) to a replica. A field the write makes a user field, from any
# other type or none, keeps only the values that are entity ids: a client
# builds a person's address from the value, and fetches it with the session,
# so a value written while the owner had the field as text must not become one
# (value_write refuses the same values as they arrive).
def field_write(project_id, row, guard=None):
	previous = mochi.db.row("select fieldtype from fields where project=? and class=? and id=?", project_id, row["class"], row["id"])
	if not row_merge("fields", ["project", "class", "id"], row, None, guard):
		return False
	if row["fieldtype"] == "user" and (not previous or previous["fieldtype"] != "user"):
		for value in mochi.db.rows("select v.object as object, v.value as value from \"values\" v join objects o on o.id=v.object where o.project=? and o.class=? and v.field=? and v.value!=''", project_id, row["class"], row["id"]) or []:
			if not mochi.text.valid(value["value"], "entity"):
				row_remove("values", "object=? and field=?", [value["object"], row["id"]])
	return True

# design_merge(project_id, schema) -> whether it skipped a late row: upserts the
# design tables from a dump in event_schema's flat shape. Editable rows are
# upserted in place so child foreign keys survive; natural-key rows (hierarchy,
# view_classes) are insert or ignore. A row whose parent the replica does not
# hold (the class of a field, hierarchy rule or view class, the field of an
# option) is late: the owner made the parent after the part that would have
# carried it was read. Its foreign key would abort the merge, so it is skipped.
def design_merge(project_id, schema):
	late = False
	for c in sequence(schema.get("classes")):
		if type(c) != "dict":
			continue
		row_merge("classes", ["project", "id"], {"project": project_id, "id": c.get("id", ""), "name": c.get("name", ""), "rank": c.get("rank", 0), "requests": c.get("requests", ""), "title": c.get("title", "title")}, None, schema_guard("projects", "id=? and owner=0", project_id))
	for f in sequence(schema.get("fields")):
		if type(f) != "dict":
			continue
		field = field_row(project_id, f)
		if not field:
			continue
		if not schema_class(project_id, field["class"]):
			late = True
			continue
		field_write(project_id, field, schema_guard("classes", "project=? and id=?", project_id, field["class"]))
	for o in sequence(schema.get("options")):
		if type(o) != "dict":
			continue
		if not mochi.db.exists("select 1 from fields where project=? and class=? and id=?", project_id, o.get("class", ""), o.get("field", "")):
			late = True
			continue
		row_merge("options", ["project", "class", "field", "id"], {"project": project_id, "class": o.get("class", ""), "field": o.get("field", ""), "id": o.get("id", ""), "name": o.get("name", ""), "colour": o.get("colour", ""), "icon": o.get("icon", ""), "rank": o.get("rank", 0)}, None, schema_guard("fields", "project=? and class=? and id=?", project_id, o.get("class", ""), o.get("field", "")))
	for h in sequence(schema.get("hierarchy")):
		if type(h) != "dict":
			continue
		if not schema_class(project_id, h.get("class", "")):
			late = True
			continue
		for parent in sequence(h.get("parents")):
			# (project, class, parent) is the full primary key; there
			# is no editable payload to reconcile, so ignore is right.
			row_merge("hierarchy", ["project", "class", "parent"], {"project": project_id, "class": h.get("class", ""), "parent": parent}, None, schema_guard("classes", "project=? and id=?", project_id, h.get("class", "")))
	for v in sequence(schema.get("views")):
		if type(v) != "dict":
			continue
		view_id = v.get("id", "")
		row_merge("views", ["project", "id"], {"project": project_id, "id": view_id, "name": v.get("name", ""), "viewtype": v.get("viewtype", "board"), "filter": v.get("filter", ""), "columns": v.get("columns", ""), "rows": v.get("rows", ""), "sort": v.get("sort", ""), "direction": v.get("direction", "asc"), "rank": v.get("rank", 0), "border": v.get("border", ""), "show": view_show(v.get("show")) or ""}, None, schema_guard("projects", "id=? and owner=0", project_id))
		fields_csv = v.get("fields", "")
		if type(fields_csv) == "string" and fields_csv:
			rank = 0
			for field_id in fields_csv.split(","):
				if field_id:
					# view_fields has an editable rank; reconcile it.
					row_merge("view_fields", ["project", "view", "field"], {"project": project_id, "view": view_id, "field": field_id, "rank": rank}, None, schema_guard("views", "project=? and id=?", project_id, view_id))
					rank += 1
		classes_csv = v.get("classes", "")
		if type(classes_csv) == "string" and classes_csv:
			for class_id in classes_csv.split(","):
				if not class_id:
					continue
				if not schema_class(project_id, class_id):
					late = True
					continue
				# (project, view, class) has no payload columns.
				row_merge("view_classes", ["project", "view", "class"], {"project": project_id, "view": view_id, "class": class_id}, None, schema_guard("views v join classes c on c.project=v.project", "v.project=? and v.id=? and c.id=?", project_id, view_id, class_id))
	return late

# schema_guard(source, where, arguments...) -> the condition, and its
# arguments, a row from the owner is written under (row_merge): the parent its
# foreign key needs is held. Checked in the statement that writes the row, so a
# purge beside the merge, between a separate check and the write, cannot leave
# the write to fail on the key.
def schema_guard(source, where, *arguments):
	return "exists (select 1 from " + source + " where " + where + ")", list(arguments)

# Does the replica hold this class of the project? A field, hierarchy rule, view
# class or object lands only on one it does.
def schema_class(project_id, class_id):
	return type(class_id) == "string" and class_id != "" and mochi.db.exists("select 1 from classes where project=? and id=?", project_id, class_id)

# design_named(schema) -> the key of every design row a dump names, list by list
# (SCHEMA_DESIGN) as schema_holdings keys the design the replica holds.
def design_named(schema):
	named = {}
	for name in SCHEMA_DESIGN:
		named[name] = {}
	for c in sequence(schema.get("classes")):
		if type(c) == "dict":
			named["classes"][c.get("id", "")] = True
	for f in sequence(schema.get("fields")):
		if type(f) == "dict":
			named["fields"][(f.get("class", ""), f.get("id", ""))] = True
	for o in sequence(schema.get("options")):
		if type(o) == "dict":
			named["options"][(o.get("class", ""), o.get("field", ""), o.get("id", ""))] = True
	for h in sequence(schema.get("hierarchy")):
		if type(h) == "dict":
			for parent in sequence(h.get("parents")):
				named["hierarchy"][(h.get("class", ""), parent)] = True
	for v in sequence(schema.get("views")):
		if type(v) != "dict":
			continue
		view_id = v.get("id", "")
		named["views"][view_id] = True
		fields_csv = v.get("fields", "")
		for field_id in (fields_csv if type(fields_csv) == "string" else "").split(","):
			if field_id:
				named["view_fields"][(view_id, field_id)] = True
		classes_csv = v.get("classes", "")
		for class_id in (classes_csv if type(classes_csv) == "string" else "").split(","):
			if class_id:
				named["view_classes"][(view_id, class_id)] = True
	return named

# design_prune(project_id, schema, held) removes every design row the dump does
# not name: the dump is the owner's whole design, so a local row absent from it
# was deleted owner-side. With held (schema_holdings' design), only rows the
# replica held before the pull began are candidates, since a part read before a
# row existed could not name it. Children go before parents. A class that
# objects still reference is kept - objects carry a foreign key to it and SQLite
# checks that per deleted row - and goes on the resync that removes those
# objects. permit, when given, is the condition and its arguments every delete
# runs under (schema_permit).
def design_prune(project_id, schema, held=None, permit=None):
	named = design_named(schema)

	def stray(table, key):
		return key not in named[table] and (held == None or key in held[table])

	def remove(table, where, args):
		if permit:
			row_remove(table, "(" + where + ") and " + permit[0], list(args) + permit[1])
		else:
			row_remove(table, where, args)

	for row in (mochi.db.rows("select view, field from view_fields where project=?", project_id) or []):
		if stray("view_fields", (row["view"], row["field"])):
			remove("view_fields", "project=? and view=? and field=?", [project_id, row["view"], row["field"]])
	for row in (mochi.db.rows("select view, class from view_classes where project=?", project_id) or []):
		if stray("view_classes", (row["view"], row["class"])):
			remove("view_classes", "project=? and view=? and class=?", [project_id, row["view"], row["class"]])
	for row in (mochi.db.rows("select id from views where project=?", project_id) or []):
		if stray("views", row["id"]):
			remove("views", "project=? and id=?", [project_id, row["id"]])
	for row in (mochi.db.rows("select class, field, id from options where project=?", project_id) or []):
		if stray("options", (row["class"], row["field"], row["id"])):
			remove("options", "project=? and class=? and field=? and id=?", [project_id, row["class"], row["field"], row["id"]])
	for row in (mochi.db.rows("select class, id from fields where project=?", project_id) or []):
		if stray("fields", (row["class"], row["id"])):
			remove("fields", "project=? and class=? and id=?", [project_id, row["class"], row["id"]])
	for row in (mochi.db.rows("select class, parent from hierarchy where project=?", project_id) or []):
		if stray("hierarchy", (row["class"], row["parent"])):
			remove("hierarchy", "project=? and class=? and parent=?", [project_id, row["class"], row["parent"]])
	for row in (mochi.db.rows("select id from classes where project=?", project_id) or []):
		if stray("classes", row["id"]) and not mochi.db.exists("select 1 from objects where project=? and class=?", project_id, row["id"]):
			remove("classes", "project=? and id=?", [project_id, row["id"]])

# schema_fetch(project_id, peer, part) -> one part of the owner's schema, or
# None. An owner that predates parts ignores `part` and answers the whole schema,
# which carries no `next` and so is complete on its own.
#
# Fault point "fail/fetch": the request is lost, and gets nothing. Development
# value "schema/whole": it asks without a part, as a subscriber from before
# parts did.
def schema_fetch(project_id, peer, part):
	if development("fail/fetch", False):
		return None
	asked = {} if development("schema/whole", False) else {"part": part}
	return remote_dict(mochi.remote.request(project_id, "projects", "schema", asked, peer))

# A part (a reply echoing its cursor) is held to the rows a part may carry,
# across all its lists. A whole schema from an owner that predates parts is not.
def schema_bounded(schema):
	if schema.get("part") == None:
		return True
	rows = 0
	for name in SCHEMA_LISTS:
		value = schema.get(name)
		if value != None and type(value) not in ["list", "tuple"]:
			return False
		rows += len(value or [])
	return rows <= development("schema/rows", SCHEMA_ROWS)

# Apply a schema to the local database: schema is a part already received, or
# a whole schema, and the parts after it are pulled from the owner and applied
# in turn until budget seconds have passed since started; parts counts the parts
# the pull took before this one. Editable tables are upserted in place so child
# foreign keys survive; append-only and natural-key tables (activity, links,
# view_classes, view_fields, hierarchy) stay insert or ignore. Returns whether
# the last part arrived, and the replica is then populated.
#
# held is what the replica held before the pull began (schema_holdings), in the
# call that begins a pull that prunes, or None. Once the last part has landed, a
# held row the pull did not name was deleted owner-side and goes; a row that
# arrived while the pull ran is never pruned, since a part read before it
# existed could not name it. A pull that stops early prunes nothing: it names
# too little. One that runs out of time is continued by schedule_schema, and one
# whose part goes unanswered is tried again a few times; what it may still prune
# goes with it in holdings (schema_keep). pull is the pull's state (schema_pull),
# which its continuations carry. A pull that is no longer the replica's own
# (schema_current) - the replica was dropped, or a newer pull replaced it -
# stops where it finds that out, and applies no part after.
def insert_schema(project_id, schema, peer="", started=None, held=None, parts=0, budget=None, pull=None):
	if started == None:
		started = mochi.time.now()
	if budget == None:
		budget = development("schema/time", SCHEMA_TIME)
	pull = schema_pull(pull)
	survivors = {"design": {"classes": [], "fields": [], "options": [], "hierarchy": [], "views": []},
		"objects": {}, "comments": {}, "values": {}, "attachments": {}, "links": {}, "members": {}, "requests": {}}
	most = development("schema/parts", SCHEMA_PARTS)
	for _ in range(most):
		if parts >= most:
			break
		parts += 1
		if not schema_bounded(schema):
			break
		if not schema_current(project_id, pull):
			return False
		if schema_merge(project_id, schema, survivors):
			pull["late"] = True
		# Checked again once the part is applied, so also before every fetch
		# the loop makes: a purge that ran while the part was applied left the
		# attachments it stored after the purge's own clearing.
		if not schema_current(project_id, pull):
			schema_stray(survivors)
			return False
		next = schema.get("next")
		if next == None:
			return schema_finish(project_id, survivors, held, pull)
		if not schema_cursor(next):
			break
		# Fault point "fail/pull": the pull ends here with an error, as the
		# time limit of the action or event it runs in would end it.
		if development("fail/pull", False):
			fail("the pull is stopped by the fault point fail/pull")
		if mochi.time.now() - started >= budget:
			# Fault point "hold/keep": the seconds the pull waits before it
			# keeps what it may still prune, so a flow drops the project there.
			development_hold("hold/keep")
			schema_keep(project_id, survivors, held, pull)
			schema_resume(project_id, "stopped", next, parts, 0, pull)
			return False
		# The pull is under way for as long as it fetches: request_resync
		# starts no second one beside it.
		row_set("projects", "id=?", [project_id], {"synced": mochi.time.now()})
		schema = schema_fetch(project_id, peer, next)
		if not schema or schema.get("error"):
			outcome = schema_outcome(schema)
			if outcome == "unanswered":
				schema_keep(project_id, survivors, held, pull)
			schema_resume(project_id, outcome, next, parts, 0, pull)
			return False
	# A part broke a bound, or the pull reached its cap: it waits for the next
	# resync, so its rows go.
	schema_end(project_id, pull)
	return False

# schema_pull(value) -> a pull's state as its continuations carry it: id names
# its rows in holdings (schema_begin), prune says it reconciles deletions once
# its last part lands, late says a part named a row whose parent the replica did
# not hold yet, and repeat says the pull is the fresh one a late pull asked for.
# A continuation scheduled before pulls carried an id has none, and stops.
def schema_pull(value):
	pull = {"id": "", "prune": False, "late": False, "repeat": False}
	if type(value) == "dict":
		if type(value.get("id")) == "string" and mochi.text.valid(value["id"], "id"):
			pull["id"] = value["id"]
		pull["prune"] = value.get("prune") == True
		pull["late"] = value.get("late") == True
		pull["repeat"] = value.get("repeat") == True
	return pull

# A pull's rows in holdings, beside what it may still prune (schema_keep): the
# row with an empty list and key says the pull is the replica's own, and the one
# with an empty list and the key SCHEMA_PRUNE says it may still prune. A purge
# deletes every row of the project, a newer pull the rows of every pull before
# it (schema_claim), and a live event every row but the first kind
# (schema_cancel).
SCHEMA_PRUNE = "prune"

# schema_begin(project_id, prune, repeat) -> the state of a new pull of the
# replica (schema_pull), with its rows in holdings. Written only while the
# replica is held, so a pull that begins beside a purge has none and stops at
# its first part.
def schema_begin(project_id, prune, repeat=False):
	pull = {"id": mochi.uid(), "prune": prune, "late": False, "repeat": repeat}
	mochi.db.execute("insert or ignore into holdings (project, pull, list, key) select ?, ?, '', '' where exists (select 1 from projects where id=? and owner=0)", project_id, pull["id"], project_id)
	if prune:
		mochi.db.execute("insert or ignore into holdings (project, pull, list, key) select ?, ?, '', ? where exists (select 1 from projects where id=? and owner=0)", project_id, pull["id"], SCHEMA_PRUNE, project_id)
	return pull

# schema_claim(project_id, pull): a pull whose first part has arrived replaces
# every pull of the replica before it, which stops at its next part, and
# whatever rows an abandoned one left.
def schema_claim(project_id, pull):
	mochi.db.execute("delete from holdings where project=? and pull!=?", project_id, pull["id"])

# schema_end(project_id, pull): a pull that finished, or stopped for good,
# leaves no rows behind.
def schema_end(project_id, pull):
	mochi.db.execute("delete from holdings where project=? and pull=?", project_id, pull["id"])

# schema_current(project_id, pull) -> whether the pull is still the replica's
# own.
def schema_current(project_id, pull):
	return pull["id"] != "" and mochi.db.exists("select 1 from holdings where project=? and pull=? and list='' and key=''", project_id, pull["id"])

# schema_cancel(project_id): a live event writes to the replica, so a pull under
# way prunes nothing. It could otherwise prune a row the event wrote: the owner
# removes a row the pull held, the pull reads that list without it, and the
# owner puts the row back before the pull's last part lands. What the owner
# deleted meanwhile waits for the next resync.
def schema_cancel(project_id):
	mochi.db.execute("delete from holdings where project=? and key!=''", project_id)

# schema_permit(project_id, pull) -> the condition, and its arguments, under
# which a pull's prune deletes a row or keeps one to prune: the pull may still
# prune. Checked in the statement itself, so a live event that lands while the
# prune runs stops the rest of it.
def schema_permit(project_id, pull):
	return "exists (select 1 from holdings where project=? and pull=? and list='' and key=?)", [project_id, pull, SCHEMA_PRUNE]

# schema_finish(project_id, survivors, held, pull) -> whether the pull completed
# the replica: the last part has landed. A pull that prunes reconciles deletions
# against what the replica held before it began: held, when it finishes in the
# call that began it, else what its continuations left in holdings. The replica
# is marked populated only while the pull is still its own, in the same
# statement. A pull that skipped late rows asks for one fresh pull once
# request_resync's throttle has passed, unless it is that fresh pull.
def schema_finish(project_id, survivors, held, pull):
	if pull["prune"]:
		if held == None:
			held = schema_kept(project_id, pull["id"])
		schema_prune(project_id, survivors, held, pull["id"])
	current = mochi.db.execute("update projects set populated=1 where id=? and owner=0 and exists (select 1 from holdings where project=? and pull=? and list='' and key='')", project_id, project_id, pull["id"]) > 0
	schema_end(project_id, pull)
	if current and pull["late"] and not pull["repeat"]:
		mochi.schedule.after("schedule_resync", {"project": project_id}, development("schema/late", SCHEMA_LATE))
	return current

# schema_keep(project_id, survivors, held, pull) records, as a pull that prunes
# hands the rest to a continuation, what its last part may still prune. The call
# that began the pull writes the rows the replica held before it (held) that no
# part so far has named, while the pull may still prune; a continuation strikes
# out the rows its own parts named.
def schema_keep(project_id, survivors, held, pull):
	if not pull["prune"]:
		return
	named = schema_named(survivors)
	if held != None:
		rows = []
		for name in SCHEMA_HELD:
			for key in schema_held(held, name):
				if key not in named[name]:
					rows.append([name, json.encode(key)])
		condition, arguments = schema_permit(project_id, pull["id"])
		for start in range(0, len(rows), SCHEMA_BATCH):
			batch = rows[start:start + SCHEMA_BATCH]
			mochi.db.execute("insert or ignore into holdings (project, pull, list, key) select ?, ?, column1, column2 from (values " + ", ".join(["(?, ?)"] * len(batch)) + ") where " + condition, [project_id, pull["id"]] + [value for row in batch for value in row] + arguments)
		return
	for name in SCHEMA_HELD:
		keys = [json.encode(key) for key in named[name]]
		for start in range(0, len(keys), SCHEMA_BATCH):
			batch = keys[start:start + SCHEMA_BATCH]
			mochi.db.execute("delete from holdings where project=? and pull=? and list=? and key in (" + ", ".join(["?"] * len(batch)) + ")", [project_id, pull["id"], name] + batch)

# schema_kept(project_id, pull) -> what a pull's continuations left it to
# prune, shaped as schema_holdings shapes it: nothing, once a live event
# cancelled the prune.
def schema_kept(project_id, pull):
	held = schema_blank()
	for row in mochi.db.rows("select list, key from holdings where project=? and pull=? and list!=''", project_id, pull) or []:
		if row["list"] not in SCHEMA_HELD:
			continue
		key = json.decode(row["key"])
		if type(key) == "list":
			key = tuple(key)
		schema_held(held, row["list"])[key] = True
	return held

# schema_stray(survivors) removes the attachment rows a part stored on an object
# or comment a purge removed beside it: attachments carry no foreign key, so
# nothing else stops one outliving what it is attached to.
def schema_stray(survivors):
	ids = [id for id in survivors["attachments"] if type(id) == "string" and id]
	for start in range(0, len(ids), SCHEMA_BATCH):
		batch = ids[start:start + SCHEMA_BATCH]
		mochi.db.execute("delete from attachments where entity!='' and id in (" + ", ".join(["?"] * len(batch)) + ") and ((kind='object' and object not in (select id from objects)) or (kind='comment' and object not in (select id from comments)))", batch)

# schema_outcome(reply) -> "unanswered" when a part could not be fetched at all,
# "failed" when the owner answered with a refusal.
def schema_outcome(reply):
	return "unanswered" if not reply or reply.get("transport") else "failed"

# schema_resume(project_id, outcome, cursor, parts, attempt, pull) leaves the
# rest of a pull that stopped short to a continuation: at once when its time ran
# out, and after a pause when a part went unanswered, SCHEMA_RETRIES times in a
# row at most. A pull the owner refused, or whose retries ran out, waits for the
# next resync, and its rows go.
def schema_resume(project_id, outcome, cursor, parts, attempt=0, pull=None):
	pull = schema_pull(pull)
	data = {"project": project_id, "cursor": cursor, "parts": parts, "pull": pull}
	if outcome == "stopped":
		data["attempt"] = 0
		mochi.schedule.after("schedule_schema", data, development("schema/wait", SCHEMA_WAIT))
	elif outcome == "unanswered" and attempt < SCHEMA_RETRIES:
		data["attempt"] = attempt + 1
		mochi.schedule.after("schedule_schema", data, 60 * (attempt + 1) * (attempt + 1))
	else:
		schema_end(project_id, pull)

# schema_completed(project_id): a pull reached the last part, so the replica
# holds the owner's state and its idle timer starts again.
def schema_completed(project_id):
	mochi.broadcast.touch(project_id)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "project/resynced", "project": project_id})

# schedule_schema(e): a continuation of a pull schema_resume left, taking the
# parts from its cursor on, within its own time. Its own survivors are only the
# parts it took, so what it prunes comes from holdings (schema_finish). One whose
# pull is no longer the replica's own - the subscription it belonged to was
# dropped, even if a new one has since taken its place, or a newer pull replaced
# it - does nothing.
def schedule_schema(e):
	if e.source != "schedule":
		return
	project_id = e.data.get("project", "")
	cursor = e.data.get("cursor")
	if not mochi.text.valid(project_id, "entity") or not schema_cursor(cursor):
		return
	row = mochi.db.row("select server from projects where id=? and owner=0", project_id)
	if not row:
		return
	pull = schema_pull(e.data.get("pull"))
	if not schema_current(project_id, pull):
		return
	parts = schema_count(e.data.get("parts"))
	attempt = schema_count(e.data.get("attempt"))
	started = mochi.time.now()
	row_set("projects", "id=?", [project_id], {"synced": started})
	server = row["server"] or ""
	peer = mochi.remote.peer(server) if server else ""
	schema = schema_fetch(project_id, peer, cursor)
	if not schema or schema.get("error"):
		schema_resume(project_id, schema_outcome(schema), cursor, parts, attempt, pull)
		return
	if insert_schema(project_id, schema, peer, started, None, parts, None, pull):
		schema_completed(project_id)

# schema_count(value) -> a count carried in a schedule's data, or 0.
def schema_count(value):
	if type(value) in ["int", "float"] and value > 0:
		return int(value)
	return 0

# schema_blank() -> empty holdings, in schema_holdings' shape: the design's
# lists under "design", the rest at the top.
def schema_blank():
	held = {"design": {}}
	for name in SCHEMA_HELD:
		if name in SCHEMA_DESIGN:
			held["design"][name] = {}
		else:
			held[name] = {}
	return held

# schema_held(held, name) -> one list of holdings, wherever schema_holdings
# keeps it.
def schema_held(held, name):
	return held["design"][name] if name in SCHEMA_DESIGN else held[name]

# schema_named(survivors) -> the key of every row a pull's parts named, list by
# list (SCHEMA_HELD) as schema_holdings keys what the replica holds.
def schema_named(survivors):
	named = design_named(survivors["design"])
	for name in SCHEMA_HELD:
		if name not in SCHEMA_DESIGN:
			named[name] = survivors[name]
	return named

# schema_holdings(project_id) -> what the replica holds of the project, keyed
# as schema_prune and design_prune compare it: the rows a complete pull may
# prune.
def schema_holdings(project_id):
	held = schema_blank()
	for row in mochi.db.rows("select id from objects where project=?", project_id) or []:
		held["objects"][row["id"]] = True
	for row in mochi.db.rows("select c.id as id from comments c join objects o on c.object=o.id where o.project=?", project_id) or []:
		held["comments"][row["id"]] = True
	for row in mochi.db.rows("select v.object as object, v.field as field from \"values\" v join objects o on o.id=v.object where o.project=?", project_id) or []:
		held["values"][(row["object"], row["field"])] = True
	for row in mochi.db.rows("select id from attachments where entity!='' and ((kind='object' and object in (select id from objects where project=?)) or (kind='comment' and object in (select c.id from comments c join objects o on o.id=c.object where o.project=?)))", project_id, project_id) or []:
		held["attachments"][row["id"]] = True
	for row in mochi.db.rows("select source, target, linktype from links where project=?", project_id) or []:
		held["links"][(row["source"], row["target"], row["linktype"])] = True
	for row in mochi.db.rows("select id from subscribers where project=?", project_id) or []:
		held["members"][row["id"]] = True
	for row in mochi.db.rows("select r.id as id from requests r join objects o on o.id=r.object where o.project=?", project_id) or []:
		held["requests"][row["id"]] = True
	design = held["design"]
	for row in mochi.db.rows("select id from classes where project=?", project_id) or []:
		design["classes"][row["id"]] = True
	for row in mochi.db.rows("select class, id from fields where project=?", project_id) or []:
		design["fields"][(row["class"], row["id"])] = True
	for row in mochi.db.rows("select class, field, id from options where project=?", project_id) or []:
		design["options"][(row["class"], row["field"], row["id"])] = True
	for row in mochi.db.rows("select class, parent from hierarchy where project=?", project_id) or []:
		design["hierarchy"][(row["class"], row["parent"])] = True
	for row in mochi.db.rows("select id from views where project=?", project_id) or []:
		design["views"][row["id"]] = True
	for row in mochi.db.rows("select view, field from view_fields where project=?", project_id) or []:
		design["view_fields"][(row["view"], row["field"])] = True
	for row in mochi.db.rows("select view, class from view_classes where project=?", project_id) or []:
		design["view_classes"][(row["view"], row["class"])] = True
	return held

# schema_merge(project_id, schema, survivors) -> whether it skipped a late row:
# applies one part, or a whole schema, recording every row it names in
# survivors. A whole schema from an owner that predates parts nests values,
# comments, activity and attachments in each object; a part sends them as flat
# lists of their own. A late row (design_merge), or an object whose class the
# replica does not hold, is skipped and stays among the survivors, so a copy the
# replica already holds is not pruned.
def schema_merge(project_id, schema, survivors):
	# Reconcile the project row itself (name / description / prefix).
	# UPDATE only - the project row was created at subscribe time and
	# we never want to flip owner away from 0 on a resync. Idempotent
	# when the subscriber's row already matches.
	project_data = schema.get("project")
	if type(project_data) == "dict":
		row_set("projects", "id=? and owner=0", [project_id], {"name": project_data.get("name", ""), "description": project_data.get("description", ""), "prefix": project_data.get("prefix", "PROJ")})
		owner_record(project_id, project_data.get("owner"))
	late = design_merge(project_id, schema)
	members_merge(project_id, schema.get("members"), survivors["members"])
	for name in survivors["design"]:
		survivors["design"][name].extend(sequence(schema.get(name)))
	for obj in sequence(schema.get("objects")):
		if type(obj) != "dict":
			continue
		object_id = obj.get("id", "")
		if not identifier(object_id):
			continue
		survivors["objects"][object_id] = True
		# Never adopt/reassign an object that already belongs to another
		# project, or an id a comment holds - a malicious owner's dump could
		# otherwise hijack our other projects' rows.
		if foreign_object(object_id, project_id):
			continue
		# A late object is skipped; the rows nested in it below are still
		# named, and land only on an object the replica holds. One the replica
		# holds at a later version than the part's, which a change broadcast
		# since the owner read the part has reached, keeps its row
		# (version_take), checked in the same statement as the write.
		version = owner_version(obj.get("version"))
		if schema_class(project_id, obj.get("class", "")):
			row = {"id": object_id, "project": project_id, "class": obj["class"], "number": number(obj.get("number")), "parent": text(obj.get("parent")), "rank": rank_copy(obj.get("rank")), "created": number(obj.get("created")), "updated": number(obj.get("updated"))}
			guard = schema_guard("classes", "project=? and id=?", project_id, obj["class"])
			if version != None:
				row["version"] = version
				guard = (guard[0] + " and not exists (select 1 from objects where id=? and version>?)", guard[1] + [object_id, version])
			object_merge(row, guard)
		else:
			late = True
		schema_attachments(project_id, survivors, object_id, obj.get("attachments"), "object")
		values = obj.get("values")
		if type(values) == "dict":
			for field in values:
				schema_value(project_id, survivors, {"object": object_id, "field": field, "value": values[field], "version": version})
		for c in sequence(obj.get("comments")):
			if type(c) == "dict" and schema_comment(project_id, survivors, dict(c, object=object_id)):
				late = True
		for act in sequence(obj.get("activity")):
			if type(act) == "dict":
				schema_activity(project_id, dict(act, object=object_id))
	for v in sequence(schema.get("values")):
		if type(v) == "dict":
			schema_value(project_id, survivors, v)
	for c in sequence(schema.get("comments")):
		if type(c) == "dict" and schema_comment(project_id, survivors, c):
			late = True
	for act in sequence(schema.get("activity")):
		if type(act) == "dict":
			schema_activity(project_id, act)
	containers = {}
	for att in sequence(schema.get("attachments")):
		if type(att) == "dict" and type(att.get("object")) == "string":
			containers.setdefault(att["object"], []).append(att)
	for container in containers:
		# The table holding the container decides its kind, never the row's
		# claim; an id both tables hold in the project answers to neither.
		kinds = [kind for kind in attachment_kinds if container_in_project(container, kind, project_id)]
		schema_attachments(project_id, survivors, container, containers[container], kinds[0] if len(kinds) == 1 else None)
	for l in sequence(schema.get("links")):
		if type(l) != "dict":
			continue
		source = text(l.get("source"))
		target = text(l.get("target"))
		# A type the link handlers do not know is read as the sync batch reads
		# it: a link stored under it could not be matched by a delete.
		linktype = l.get("linktype")
		if linktype not in ["blocks", "relates", "duplicates"]:
			linktype = "relates"
		survivors["links"][(source, target, linktype)] = True
		# (project, source, target, linktype) is the full key; links
		# are created/deleted, never edited in place.
		if not link_endpoints_bound(project_id, source, target):
			continue
		row_merge("links", ["source", "target", "linktype"], {"project": project_id, "source": source, "target": target, "linktype": linktype, "created": 0}, None, schema_guard("objects s join objects t on t.project=s.project", "s.project=? and s.id=? and t.id=?", project_id, source, target))
	# Merge requests, reduced as a live request/create is (request_row); one
	# on an object the replica does not hold is named, so a copy is not
	# pruned, and lands with the next pull that brings its object.
	now = mochi.time.now()
	for req in sequence(schema.get("requests")):
		if type(req) != "dict" or not identifier(req.get("id")):
			continue
		survivors["requests"][req["id"]] = True
		row = request_row(project_id, req, now)
		if row:
			row_merge("requests", ["id"], row, None, schema_guard("objects", "id=? and project=?", row["object"], project_id))
	return late

# owner_record(project_id, owner): a replica records which member of the roster
# owns the project, as the owner names it, so the owner-name readers
# (project_owner_name, the project list) name the right person.
def owner_record(project_id, owner):
	if type(owner) == "string" and mochi.text.valid(owner, "entity"):
		row_set("projects", "id=? and owner=0", [project_id], {"identity": owner})

# members_merge(project_id, members, survivors) writes the owner's roster
# (members_dump) into a replica's subscribers, recording each member it names
# in survivors (a dict) for the prune. A row whose id is not an entity is
# skipped; a name that is not a line of text is kept empty.
def members_merge(project_id, members, survivors):
	now = mochi.time.now()
	for m in sequence(members):
		if type(m) != "dict" or type(m.get("id")) != "string" or not mochi.text.valid(m["id"], "entity"):
			continue
		if survivors != None:
			survivors[m["id"]] = True
		member_write(project_id, m["id"], m.get("name"), now)

# member_write(project_id, member, name, now) records one member of the owner's
# roster on a replica, updating the name of one it holds.
def member_write(project_id, member, name, now):
	if type(name) != "string" or not mochi.text.valid(name, "line"):
		name = ""
	mochi.db.execute("insert into subscribers (project, id, name, subscribed) select ?, ?, ?, ? where exists (select 1 from projects where id=? and owner=0) on conflict (project, id) do update set name=excluded.name", project_id, member, name, now, project_id)

# A value, comment or activity row lands only on an object of this project.
def schema_value(project_id, survivors, v):
	field = v.get("field")
	if type(field) != "string" or not field:
		return
	survivors["values"][(text(v.get("object")), field)] = True
	if not object_bound(project_id, v.get("object", "")):
		return
	# A value read at the object's version lands only on a copy not past it, in
	# the same statement: a change broadcast since the owner read the part
	# stands (version_take). From an owner that predates versions, every value
	# lands.
	version = owner_version(v.get("version"))
	guard = schema_guard("objects", "id=?", v["object"]) if version == None else schema_guard("objects", "id=? and version<=?", v["object"], version)
	value_write(project_id, v["object"], field, v.get("value", ""), None, guard)

# schema_comment(project_id, survivors, c) -> whether the comment is late: its
# parent is a comment the replica does not hold yet, which a later part or a
# fresh pull brings. A comment that is its own parent, or whose parent is
# anything but a comment of the same object, is refused (comment_parent).
def schema_comment(project_id, survivors, c):
	comment_id = c.get("id", "")
	if type(comment_id) != "string" or not comment_id or type(c.get("object", "")) != "string":
		return False
	survivors["comments"][comment_id] = True
	# Skip a comment id that already belongs to another project's object, or
	# that an object holds.
	if foreign_comment(comment_id, project_id):
		return False
	if not object_bound(project_id, c.get("object", "")):
		return False
	parent = comment_parent(comment_id, c["object"], c.get("parent", ""))
	if parent == None:
		return False
	if parent == False:
		return True
	comment_merge({"id": comment_id, "object": c["object"], "parent": parent, "author": text(c.get("author")), "name": text(c.get("name")), "content": text(c.get("content")), "created": number(c.get("created")), "edited": number(c.get("edited"))}, schema_guard("objects", "id=?", c["object"]))
	schema_attachments(project_id, survivors, comment_id, c.get("attachments"), "comment")
	return False

# comment_parent(comment_id, object_id, parent) -> the parent a comment from the
# owner is written with: "" for none, or a comment of the same object that is
# not the comment itself nor one of its own replies, so a thread holds no loop
# and a delete walks no cycle; False when the parent is not held yet (a later
# part, chunk or event may bring it); None when it can never stand - not a
# string, the comment itself, a comment of another object, an object's id, or
# a reply of the comment, which would close a loop.
def comment_parent(comment_id, object_id, parent):
	if parent == None or parent == "":
		return ""
	if type(parent) != "string" or parent == comment_id:
		return None
	row = mochi.db.row("select object from comments where id=?", parent)
	if not row:
		if mochi.db.exists("select 1 from objects where id=?", parent):
			return None
		return False
	if row["object"] != object_id:
		return None
	# Walk up from the parent: a chain that reaches the comment would close a
	# loop. None can unless some comment already names this one as its parent.
	# Bounded by the object's comments, each visited once.
	if not mochi.db.exists("select 1 from comments where parent=?", comment_id):
		return parent
	seen = {}
	current = parent
	for _ in range(mochi.db.row("select count(*) as count from comments where object=?", object_id)["count"] + 1):
		if current == comment_id:
			return None
		if not current or current in seen:
			break
		seen[current] = True
		above = mochi.db.row("select parent from comments where id=? and object=?", current, object_id)
		current = above["parent"] if above else ""
	return parent

def schema_activity(project_id, act):
	if not identifier(act.get("id")):
		return
	if not object_bound(project_id, act.get("object", "")):
		return
	# Activity is append-only; ignore is correct. Written while its object is
	# held, as schema_guard writes the other rows.
	mochi.db.execute(
		"insert or ignore into activity (id, object, user, action, field, oldvalue, newvalue, created) select ?, ?, ?, ?, ?, ?, ?, ? where exists (select 1 from objects where id=?)",
		act["id"], act["object"], text(act.get("user")),
		text(act.get("action")), text(act.get("field")),
		text(act.get("oldvalue")), text(act.get("newvalue")),
		number(act.get("created")), act["object"]
	)

# Attachments land only on an object or comment of this project, as the kind
# the caller knows container to be; None stores nothing.
def schema_attachments(project_id, survivors, container, rows, kind):
	rows = sequence(rows)
	if not rows:
		return
	for att in rows:
		if type(att) == "dict":
			survivors["attachments"][att.get("id", "")] = True
	if not kind or not container_in_project(container, kind, project_id):
		return
	# Fault point "hold/attachment": the seconds the part waits before it
	# stores the attachments, so a flow drops the project beside it.
	development_hold("hold/attachment")
	attachment_store(rows, project_id, container, kind)  # attachment-ok: the project's own dump, pulled from it; container_in_project binds the container

# schema_prune(project_id, survivors, held, pull) removes what a complete
# schema did not name of what the replica held before the pull began: the
# schema is the owner's full state, so a held row it does not name was deleted
# owner-side.
# Strays go children before parents. Watchers, requests and activity are not
# in the schema and are cleaned only through the stray-object cascade.
#
# Nothing goes once a live event has cancelled the prune (schema_cancel). The
# rows keyed by what they hold (values, links, the design) are deleted under
# schema_permit in the statement itself, since the owner can put one back while
# the prune runs; an object, comment or attachment, keyed by an id made once,
# cannot come back, so the permit is checked as each goes.
def schema_prune(project_id, survivors, held, pull):
	permit = schema_permit(project_id, pull)

	def permitted():
		return mochi.db.exists("select 1 where " + permit[0], permit[1])

	if not permitted():
		return
	# Requests the owner deleted, before the objects they hang on.
	for row in (mochi.db.rows("select r.id as id from requests r join objects o on o.id=r.object where o.project=?", project_id) or []):
		if row["id"] in held["requests"] and row["id"] not in survivors["requests"]:
			row_remove("requests", "id=? and " + permit[0], [row["id"]] + permit[1])
	for row in (mochi.db.rows("select id from objects where project=?", project_id) or []):
		if row["id"] in held["objects"] and row["id"] not in survivors["objects"] and permitted():
			delete_object_local(project_id, row["id"], True)
	for row in (mochi.db.rows("select c.id from comments c join objects o on c.object=o.id where o.project=?", project_id) or []):
		if row["id"] in held["comments"] and row["id"] not in survivors["comments"] and permitted():
			prune_attachments(row["id"], project_id, True, "comment")
			comment_remove(row["id"])
	# Values the owner cleared, and attachments the owner deleted, on surviving
	# objects and comments. Only references to files hosted elsewhere go; never
	# this replica's own uploads (see prune_attachments).
	for row in (mochi.db.rows("select v.object as object, v.field as field from \"values\" v join objects o on o.id=v.object where o.project=?", project_id) or []):
		key = (row["object"], row["field"])
		if key in held["values"] and key not in survivors["values"]:
			row_remove("values", "object=? and field=? and " + permit[0], [row["object"], row["field"]] + permit[1])
	for row in (mochi.db.rows("select id from attachments where entity!='' and ((kind='object' and object in (select id from objects where project=?)) or (kind='comment' and object in (select c.id from comments c join objects o on o.id=c.object where o.project=?)))", project_id, project_id) or []):
		if row["id"] in held["attachments"] and row["id"] not in survivors["attachments"] and permitted():
			attachment_delete(row["id"])  # attachment-ok: a remote row of this project the project's own dump no longer lists
	design_prune(project_id, survivors["design"], held["design"], permit)
	for row in (mochi.db.rows("select source, target, linktype from links where project=?", project_id) or []):
		key = (row["source"], row["target"], row["linktype"])
		if key in held["links"] and key not in survivors["links"]:
			row_remove("links", "project=? and source=? and target=? and linktype=? and " + permit[0], [project_id, row["source"], row["target"], row["linktype"]] + permit[1])
	# Members who left while no member/remove reached this replica.
	for row in (mochi.db.rows("select id from subscribers where project=?", project_id) or []):
		if row["id"] in held["members"] and row["id"] not in survivors["members"]:
			row_remove("subscribers", "project=? and id=? and " + permit[0], [project_id, row["id"]] + permit[1])

# Send all existing project data to a new subscriber
def send_project_data(project_id, subscriber_id):
	batch_send(project_id, subscriber_id, project_batch(project_id))

# batch_send(project_id, subscriber_id, chunks): the chunks of one sync batch
# (project_batch) to one member, so a batch built once can go to many.
def batch_send(project_id, subscriber_id, chunks):
	h = p2p_headers(project_id, subscriber_id, "sync/batch")
	# Fault point "fail/chunks": how many of a batch's chunks, from the first,
	# are lost on the way.
	for chunk in chunks[max(development("fail/chunks", 0), 0):]:
		mochi.message.send(h, chunk)

# project_batch(project_id) -> the messages of a sync batch: the whole project,
# in chunks, each with the design, the roster (members) and the owner's
# identity (owner).
def project_batch(project_id):
	# One batched read, reshaped: classes carry their fields (with options)
	# and parents, so the subscriber can apply them top-down.
	dump = project_dump(project_id)
	parents_map = {}
	for rule in dump["hierarchy"]:
		parents_map[rule["class"]] = rule["parents"]
	options_map = {}
	for o in dump["options"]:
		options_map.setdefault((o["class"], o["field"]), []).append({"id": o["id"], "name": o["name"], "colour": o["colour"], "icon": o["icon"], "rank": o["rank"]})
	fields_map = {}
	for f in dump["fields"]:
		field_data = {name: f[name] for name in FIELD_COLUMNS if name != "class"}
		if (f["class"], f["id"]) in options_map:
			field_data["options"] = options_map[(f["class"], f["id"])]
		fields_map.setdefault(f["class"], []).append(field_data)
	classes = []
	for t in dump["classes"]:
		class_data = {"id": t["id"], "name": t["name"], "rank": t["rank"], "requests": t["requests"], "title": t["title"], "fields": fields_map.get(t["id"], [])}
		if t["id"] in parents_map:
			class_data["parents"] = parents_map[t["id"]]
		classes.append(class_data)
	# Core refuses a message over 16 MB and decodes at most 10,000 elements in
	# one array, so the objects go in bounded chunks and the links after them.
	# Every chunk carries the whole design: a subscriber that predates counting
	# prunes its design against each batch, so a chunk without it would empty
	# that subscriber's design. event_sync_batch applies the design from every
	# chunk, and prunes against it and marks the replica populated only once
	# every chunk of the sync has landed. The roster travels the same way.
	chunks = batch_chunks(dump["objects"], dump["links"])
	sync = mochi.uid()
	owner = get_owner_identity(project_id)
	messages = []
	for index, chunk in enumerate(chunks):
		messages.append({
			"project": project_id,
			"owner": owner,
			"classes": classes,
			"views": dump["views"],
			"members": dump["members"],
			"objects": chunk["objects"],
			"links": chunk["links"],
			"chunk": batch_chunk(sync, index, len(chunks)),
		})
	return messages

# batch_fragments(obj) -> [(fragment, rows, bytes)]: an object of project_dump
# cut into pieces of at most SCHEMA_ROWS rows and about SCHEMA_BYTES bytes, each
# piece carrying the object's own row and a share of its values, comments and
# activity, so an object with a long history still travels. A subscriber merges
# every piece onto the one object. Attachments stay behind: a batch never
# applied them, and the schema carries them.
def batch_fragments(obj):
	base = {"id": obj["id"], "class": obj["class"], "number": obj["number"], "parent": obj["parent"], "rank": obj["rank"], "created": obj["created"], "updated": obj["updated"], "version": obj["version"]}
	items = []
	values = obj.get("values") or {}
	for field in values:
		items.append(("values", (field, values[field]), 64 + len(str(values[field]))))
	for c in obj.get("comments") or []:
		items.append(("comments", {k: c[k] for k in c if k != "attachments"}, 64 + len(c.get("content", ""))))
	for act in obj.get("activity") or []:
		items.append(("activity", act, 64 + len(act.get("oldvalue", "")) + len(act.get("newvalue", ""))))
	fragments = []
	current = dict(base)
	rows = 1
	size = 64
	most = development("schema/rows", SCHEMA_ROWS)
	for kind, item, cost in items:
		if rows > 1 and (rows >= most or size + cost > SCHEMA_BYTES):
			fragments.append((current, rows, size))
			current = dict(base)
			rows = 1
			size = 64
		if kind == "values":
			current.setdefault("values", {})[item[0]] = item[1]
		else:
			current.setdefault(kind, []).append(item)
		rows += 1
		size += cost
	fragments.append((current, rows, size))
	return fragments

# batch_chunks(objects, links) -> [{objects, links}]: the sync batch cut into
# chunks within SCHEMA_ROWS rows and about SCHEMA_BYTES bytes, objects first,
# then the links once every object they join has gone. Always at least one.
def batch_chunks(objects, links):
	chunks = []
	current = []
	rows = 0
	size = 0
	most = development("schema/rows", SCHEMA_ROWS)
	for obj in objects:
		for fragment, fragment_rows, fragment_size in batch_fragments(obj):
			if current and (rows + fragment_rows > most or size + fragment_size > SCHEMA_BYTES):
				chunks.append({"objects": current, "links": []})
				current = []
				rows = 0
				size = 0
			current.append(fragment)
			rows += fragment_rows
			size += fragment_size
	if current or not chunks:
		chunks.append({"objects": current, "links": []})
	# Messages may arrive in any order, and a link lands only between objects
	# the subscriber holds, so each chunk of links carries the rows of the
	# objects it joins, at most two per link.
	rows = {}
	for obj in objects:
		rows[obj["id"]] = batch_fragments({k: obj[k] for k in obj if k not in ["values", "comments", "activity", "attachments"]})[0][0]
	step = most // 3 or 1
	for start in range(0, len(links), step):
		chunk = links[start:start + step]
		ends = {}
		for l in chunk:
			for end in [l["source"], l["target"]]:
				if end in rows:
					ends[end] = rows[end]
		chunks.append({"objects": list(ends.values()), "links": chunk})
	return chunks

# The most chunks one sync batch may name.
BATCH_CHUNKS = 100000
# How long a sync's chunks are held waiting for the rest. A sync that has not
# completed in that time lost a chunk; its rows go when the next chunk of the
# project arrives.
BATCH_AGE = 86400

# batch_chunk(sync, index, total) -> the chunk marker of one message of a sync
# batch: which sync it belongs to, where it falls, and how many there are.
# final names the sync's last chunk by index, for a reader that does not count:
# a CRM subscriber before counting marks its replica populated on it. A projects
# subscriber before counting reads none of the marker and marks its replica
# populated on every chunk.
def batch_chunk(sync, index, total):
	return {"sync": sync, "index": index, "total": total, "final": index == total - 1}

# batch_complete(key, chunk) -> whether this batch completes the owner's sync,
# recording it among the chunks held for key. Messages may arrive in any order,
# so a replica is complete only once it holds every chunk of one sync; chunks
# of another sync, an earlier or a later one, never count toward it, and
# completing one clears only its own rows. A marker without a total is taken
# at its final flag, and an owner that predates chunks sends one batch.
def batch_complete(key, chunk):
	if type(chunk) != "dict":
		return True
	total = chunk.get("total")
	if total == None:
		return chunk.get("final", True) == True
	index = chunk.get("index")
	sync = chunk.get("sync")
	if type(total) != "int" or type(index) != "int" or total < 1 or total > BATCH_CHUNKS or index < 0 or index >= total:
		return False
	if type(sync) != "string" or not mochi.text.valid(sync, "id"):
		return False
	now = mochi.time.now()
	mochi.db.execute("delete from chunks where project=? and sync!=? and created<?", key, sync, now - BATCH_AGE)
	mochi.db.execute("insert or ignore into chunks ( project, sync, chunk, created ) values ( ?, ?, ?, ? )", key, sync, index, now)
	if mochi.db.row("select count(*) as held from chunks where project=? and sync=?", key, sync)["held"] < total:
		return False
	mochi.db.execute("delete from chunks where project=? and sync=?", key, sync)
	return True

# Handle subscribe event from a remote user
def event_subscribe(e):
	project_id = e.header("to")

	project = mochi.db.row("select * from projects where id=? and owner=1", project_id)
	if not project:
		return

	subscriber_id = e.header("from")
	# The owner's own identity is no member: its row anchors the owner's name,
	# which a subscribe from it would rewrite (event_unsubscribe refuses it too).
	if not mochi.text.valid(subscriber_id, "entity") or subscriber_id == get_owner_identity(project_id):
		return

	# Check subscriber has at least view access
	if not check_project_access(subscriber_id, project_id, "view"):
		return

	name = e.content("name")
	if not mochi.text.valid(name, "line"):
		return

	now = mochi.time.now()
	# When this identity was last sent the project and last renamed in the
	# roster, kept where an unsubscribe does not reach, so leaving and joining
	# again resets neither window. Rows past both windows bound nothing, and
	# each subscribe clears them.
	mochi.db.execute("delete from pacing where sent<? and named<?", now - snapshot_seconds, now - snapshot_seconds)
	paced = mochi.db.row("select sent, named from pacing where project=? and id=?", project_id, subscriber_id)
	sent = paced["sent"] if paced else 0
	named = paced["named"] if paced else 0
	existing = mochi.db.row("select name from subscribers where project=? and id=?", project_id, subscriber_id)
	# A new member is stored and the roster told at once. A new name for a
	# member already held waits out snapshot_seconds from when the roster was
	# last told of them: each costs a broadcast to every member, and an
	# identity alternating two names would spend the owner's broadcast budget,
	# refusing every change the owner's projects make. The next subscribe
	# after the window, and every schema pull, carry the current name. A
	# subscribe that changes nothing writes nothing.
	joined = not existing
	renamed = existing and existing["name"] != name and now - named >= snapshot_seconds
	# Each snapshot reads and queues the whole project, so a member repeating
	# the event, or leaving and joining again, would otherwise have it read
	# and sent each time. A replica that needs it sooner pulls the schema's
	# parts itself, which are bounded and checked part by part.
	snapshot = now - sent >= snapshot_seconds
	if joined:
		row_merge("subscribers", ["project", "id"], {"project": project_id, "id": subscriber_id, "name": name, "subscribed": now})
	elif renamed:
		row_set("subscribers", "project=? and id=?", [project_id, subscriber_id], {"name": name})
	if joined or renamed or snapshot:
		row_merge("pacing", ["project", "id"], {"project": project_id, "id": subscriber_id, "sent": now if snapshot else sent, "named": now if joined or renamed else named})
	# Record them for replay now rather than waiting for the next broadcast to
	# do it, so a gap opening before that can still be healed.
	mochi.broadcast.subscriber.add(project_id, subscriber_id)

	if joined or renamed:
		# Update project timestamp
		row_set("projects", "id=?", [project_id], {"updated": now})
		# Send websocket notification for real-time UI updates
		fingerprint = mochi.entity.fingerprint(project_id)
		if fingerprint:
			mochi.websocket.write(fingerprint, {"type": "project/update", "project": project_id})
		# The other members hold the roster too: a new member, or a new name,
		# told in the window's one roster broadcast.
		roster_change(project_id, subscriber_id)

	if snapshot:
		send_project_data(project_id, subscriber_id)

# snapshot_seconds: the shortest time between two whole-project snapshots
# event_subscribe sends one subscriber.
snapshot_seconds = 3600

# Handle unsubscribe event from a remote user
def event_unsubscribe(e):
	project_id = e.header("to")

	project = mochi.db.row("select * from projects where id=? and owner=1", project_id)
	if not project:
		return

	subscriber_id = e.header("from")
	# The owner's own identity is no member to remove: its row anchors the
	# owner's name, and a message it sent itself (a stale-subscription notice
	# from its own sync batch) would otherwise take it off the roster.
	if not mochi.text.valid(subscriber_id, "entity") or subscriber_id == get_owner_identity(project_id):
		return

	# Their watcher rows, their subscriber row and core's replay record go;
	# their activity stays, the project's history (subscriber_remove). Core's
	# replay record goes even when the row went earlier; a sender who holds no
	# row changes nothing else, so a stranger cannot touch the project's
	# timestamp or tell the members of a removal that never happened.
	member = mochi.db.exists("select 1 from subscribers where project=? and id=?", project_id, subscriber_id)
	subscriber_remove(project_id, subscriber_id)
	if not member:
		return
	roster_change(project_id, subscriber_id)
	# Update project timestamp
	row_set("projects", "id=?", [project_id], {"updated": mochi.time.now()})
	# Send websocket notification
	fingerprint = mochi.entity.fingerprint(project_id)
	if fingerprint:
		mochi.websocket.write(fingerprint, {"type": "project/update", "project": project_id})

# Handle notification that a project has been deleted by its owner
def event_deleted(e):
	# The deletion notice is sent from the project entity itself, so the
	# authenticated sender IS the project. Using the from header (rather than a
	# spoofable content field) stops any peer wiping a project we subscribe to.
	project_id = e.header("from")

	# Only delete if we don't own this project
	project = mochi.db.row("select * from projects where id=? and owner=0", project_id)
	if not project:
		return

	# Delete all local data for this remote project — physical purge, so a
	# later re-share imports cleanly (see purge_project, which also clears the
	# attachments, object and comment alike).
	purge_project(project_id)

# The owner revoked our access. Sent from the project entity by
# subscribers_revalidate, so the authenticated sender is the project (as
# event_deleted). Purge the replica.
def event_access_revoke(e):
	project_id = e.header("from")

	# Only purge replicas, never a project we own
	project = mochi.db.row("select * from projects where id=? and owner=0", project_id)
	if not project:
		return

	# purge_project clears the attachments, object and comment alike.
	purge_project(project_id)

# A member joined the owner's project, or was renamed: the replica's copy of the
# roster (members_dump) takes them, for its people list, owner name and member
# avatars.
def event_member_add(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	member = e.content("id")
	if type(member) != "string" or not mochi.text.valid(member, "entity"):
		return
	member_write(project_id, member, e.content("name"), mochi.time.now())
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "project/update", "project": project_id})

# A member left the owner's project, or lost access to it.
def event_member_remove(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	member = e.content("id")
	if type(member) != "string" or not mochi.text.valid(member, "entity"):
		return
	row_remove("subscribers", "project=? and id=?", [project_id, member])
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "project/update", "project": project_id})

# The owner's roster changes of one window (roster_send): members who joined or
# were renamed, with their names, and members who left or lost access.
def event_member_roster(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	now = mochi.time.now()
	for member in sequence(e.content("added"))[:ROSTER_LIMIT]:
		if type(member) == "dict" and type(member.get("id")) == "string" and mochi.text.valid(member["id"], "entity"):
			member_write(project_id, member["id"], member.get("name"), now)
	for member in sequence(e.content("removed"))[:ROSTER_LIMIT]:
		if type(member) == "string" and mochi.text.valid(member, "entity"):
			row_remove("subscribers", "project=? and id=?", [project_id, member])
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "project/update", "project": project_id})

# ============================================================================
# Content Sync Event Handlers (received by subscribers)
# ============================================================================

# sequence(value): a peer-supplied sequence, or empty. Iterating a string or
# an int raises, ending the handler, and a dict yields its keys, which reach
# the element checks looking like data. Both list and tuple, because core
# decodes a wire array to a tuple.
def sequence(value):
	return value if type(value) in ["list", "tuple"] else []

# text(value, default="") -> value when it is a string, else default.
def text(value, default=""):
	return value if type(value) == "string" else default

# number(value, default=0) -> value as a whole number: an integer, or a float
# with no fraction (a JSON round trip turns one into the other), within what a
# column binds; else default.
def number(value, default=0):
	if type(value) == "float":
		if value != value or value <= -1000000000000000 or value >= 1000000000000000 or value != int(value):
			return default
		return int(value)
	if type(value) == "int" and value > -1000000000000000 and value < 1000000000000000:
		return value
	return default

# sync_design(e): the design tables of a sync/batch in event_schema's flat
# shape, so one reconciliation serves the resync dump and the batch alike.
def sync_design(e):
	schema = {"classes": [], "fields": [], "options": [], "hierarchy": [], "views": []}
	for t in sequence(e.content("classes")):
		if not sync_element(t, ["id", "name"]):
			continue
		schema["classes"].append({"id": t["id"], "name": t["name"], "rank": t.get("rank", 0), "requests": t.get("requests", ""), "title": t.get("title", "title")})
		schema["hierarchy"].append({"class": t["id"], "parents": [p for p in sequence(t.get("parents")) if type(p) == "string"]})
		for f in sequence(t.get("fields")):
			if not sync_element(f, ["id", "name", "fieldtype"]):
				continue
			# Every column (FIELD_COLUMNS), reduced to its type in design_merge
			# (field_row).
			field = dict(f)
			field["class"] = t["id"]
			field.pop("options", None)
			schema["fields"].append(field)
			for o in sequence(f.get("options")):
				if not sync_element(o, ["id", "name"]):
					continue
				schema["options"].append({"class": t["id"], "field": f["id"], "id": o["id"], "name": o["name"], "colour": o.get("colour", "#94a3b8"), "icon": o.get("icon", ""), "rank": o.get("rank", 0)})
	for v in sequence(e.content("views")):
		if not sync_element(v, ["id", "name", "viewtype"]):
			continue
		schema["views"].append({"id": v["id"], "name": v["name"], "viewtype": v["viewtype"], "filter": v.get("filter", ""), "columns": v.get("columns", ""), "rows": v.get("rows", ""), "sort": v.get("sort", ""), "direction": v.get("direction", ""), "rank": v.get("rank", 0), "border": v.get("border", ""), "show": v.get("show", ""), "fields": v.get("fields", ""), "classes": v.get("classes", "")})
	return schema

# sync_element: is this batch element a dict carrying every key? A peer chooses
# each element's shape, and a raised subscript ends the whole handler,
# truncating the batch.
def sync_element(item, keys):
	if type(item) != "dict":
		return False
	for key in keys:
		if item.get(key) == None:
			return False
	return True


def event_sync_batch(e):
	# Sync is sent from the project entity (p2p_headers(project_id, ...)), so the
	# authenticated sender is the project. Trust the from header, not a spoofable
	# content field, so a peer can't inject forged data into a subscribed project.
	project_id = e.header("from")
	if not project_id:
		return
	project = mochi.db.row("select id from projects where id=? and owner=0", project_id)
	if not project:
		unsubscribe_stale(e)
		return
	# A sync batch writes to the replica as a live event does (verify_subscription).
	schema_cancel(project_id)
	now = mochi.time.now()

	# The batch is the owner's whole design: apply it, and once the sync is
	# complete, drop what it no longer names (a design-replacing import). The
	# roster and the owner's identity likewise.
	schema = sync_design(e)
	design_merge(project_id, schema)
	owner_record(project_id, e.content("owner"))
	members = e.content("members")
	named = {}
	members_merge(project_id, members, named)
	# Comments whose parent this chunk does not bring, nor the replica hold
	late = False
	# Process objects
	for obj in sequence(e.content("objects")):
		if not sync_element(obj, ["id"]) or not identifier(obj["id"]):
			continue
		# Never adopt/reassign an object that already belongs to another
		# project, or an id a comment holds - a hijacking owner's batch could
		# otherwise write values, comments and activity onto our other
		# projects' rows via a colliding id (mirrors insert_schema's
		# foreign_object guard).
		if foreign_object(obj["id"], project_id):
			continue
		# The object's version (version_take): a copy of an object the batch
		# carries at a later version takes its row, and its values only while
		# no later change has reached it first. From an owner that predates
		# versions, an object held already keeps its row.
		version = owner_version(obj.get("version"))
		row = {"id": obj["id"], "project": project_id, "class": text(obj.get("class")), "number": number(obj.get("number")), "parent": text(obj.get("parent")), "rank": rank_copy(obj.get("rank")), "created": number(obj.get("created"), now), "updated": number(obj.get("updated"), now), "version": version or 0}
		if not mochi.db.exists("select 1 from objects where id=?", obj["id"]):
			# A class the replica does not hold would fail the row's foreign
			# key and abort the batch; the pull below brings both.
			if not schema_class(project_id, row["class"]):
				late = True
				continue
			object_merge(row)
		elif version != None and schema_class(project_id, row["class"]):
			row_set("objects", "id=? and project=? and version<?", [obj["id"], project_id, version], {k: row[k] for k in row if k not in ["id", "project"]})
		# Values, each through the replica's value writer (value_write)
		values = obj.get("values")
		if type(values) == "dict" and values and (version == None or mochi.db.exists("select 1 from objects where id=? and project=? and version<=?", obj["id"], project_id, version)):
			for field, value in values.items():
				value_write(project_id, obj["id"], field, value)
		# Comments, each under a parent the replica holds (comment_parent). A
		# reply the batch carries before the comment it answers waits for the
		# next pass over the object's comments; one whose parent is in another
		# chunk, or nowhere, waits for a resync.
		pending = []
		for c in sequence(obj.get("comments")):
			if not sync_element(c, ["id"]) or type(c["id"]) != "string":
				continue
			# Skip a comment id already owned by another project's object, or
			# held by an object.
			if foreign_comment(c["id"], project_id):
				continue
			if not mochi.db.exists("select 1 from comments where id=?", c["id"]):
				pending.append(c)
		for _ in range(len(pending) + 1):
			if not pending or not object_bound(project_id, obj["id"]):
				break
			later = []
			for c in pending:
				parent = comment_parent(c["id"], obj["id"], c.get("parent", ""))
				if parent == False:
					later.append(c)
				elif parent != None:
					comment_merge({"id": c["id"], "object": obj["id"], "parent": parent, "author": text(c.get("author")), "name": text(c.get("name")), "content": text(c.get("content")), "created": number(c.get("created")) or now, "edited": number(c.get("edited"))})
			if len(later) == len(pending):
				late = True
				break
			pending = later
		# Activity history
		for act in sequence(obj.get("activity")):
			if not sync_element(act, ["id"]) or not identifier(act["id"]):
				continue
			if not mochi.db.exists("select 1 from objects where id=? and project=?", obj["id"], project_id):
				continue
			mochi.db.execute(
				"insert or ignore into activity (id, object, user, action, field, oldvalue, newvalue, created) values (?, ?, ?, ?, ?, ?, ?, ?)",
				act["id"], obj["id"], text(act.get("user")), text(act.get("action")),
				text(act.get("field")), text(act.get("oldvalue")), text(act.get("newvalue")),
				number(act.get("created"), now)
			)

	# Process links
	for l in sequence(e.content("links")):
		if not sync_element(l, ["source", "target"]):
			continue
		if not link_endpoints_bound(project_id, text(l["source"]), text(l["target"])):
			continue
		linktype = l.get("linktype")
		if linktype not in ["blocks", "relates", "duplicates"]:
			linktype = "relates"
		row_merge("links", ["source", "target", "linktype"], {"project": project_id, "source": l["source"], "target": l["target"], "linktype": linktype, "created": number(l.get("created")) or now})

	# Once every chunk of the sync has landed, whatever order they arrived in:
	# drop the design rows the batch no longer names, and mark the
	# subscription's initial bulk content as arrived so the board stops showing
	# its loading state. Pruning on every chunk instead let a chunk delivered
	# after a design change take that change away again.
	if batch_complete(project_id, e.content("chunk")):
		design_prune(project_id, schema)
		# Members the owner's roster no longer names, when it carries one
		if type(members) in ("list", "tuple"):
			for row in mochi.db.rows("select id from subscribers where project=?", project_id) or []:
				if row["id"] not in named:
					row_remove("subscribers", "project=? and id=?", [project_id, row["id"]])
		row_set("projects", "id=? and owner=0", [project_id], {"populated": 1})
	if late:
		request_resync(project_id)
	# Notify UI
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "project/update", "project": project_id})

# Design replaced wholesale by the owner (a design import): reconcile the
# design tables against the dump, which is in event_schema's shape.
def event_design_replace(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	schema = e.content("design")
	if type(schema) != "dict":
		return
	design_merge(project_id, schema)
	design_prune(project_id, schema)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "project/update", "project": project_id})

# Tell a project owner to drop this member when a broadcast arrives for a
# project we no longer hold: subscribe writes the local row before notifying the
# owner, so a missing row is always a stale roster entry. Headers invert:
# from=project, to=this member.
#
# A project this user owns is no stale subscription: a message from it to one of
# this user's identities (the owner's own, which a direct send delivers back
# here) is the owner's own traffic, and an unsubscribe would take the owner off
# its own roster.
def unsubscribe_stale(e):
	project_id = e.header("from")
	member_id = e.header("to")
	if not project_id or not member_id:
		return
	if mochi.db.exists("select 1 from projects where id=? and owner=1", project_id):
		return
	mochi.message.send(p2p_headers(member_id, project_id, "unsubscribe"), {})

def verify_subscription(e):
	# Broadcasts are sent from the project entity itself (broadcast_event uses
	# from=project_id), so the authenticated P2P sender IS the project. Trust the
	# from header as the project id rather than a spoofable content field, so a
	# peer can't push forged state into a project we subscribe to.
	project_id = e.header("from")
	if not project_id:
		return None
	project = mochi.db.row("select id from projects where id=? and owner=0", project_id)
	if not project:
		unsubscribe_stale(e)
		return None
	# Every live event that writes to a replica comes through here, so here a
	# pull under way stops pruning: it could prune what the event writes.
	schema_cancel(project_id)
	return project_id

# Project updated
def event_project_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	name = e.content("name")
	description = e.content("description")
	prefix = e.content("prefix")
	if name != None:
		row_set("projects", "id=?", [project_id], {"name": name})
	if description != None:
		row_set("projects", "id=?", [project_id], {"description": description})
	if prefix != None:
		row_set("projects", "id=?", [project_id], {"prefix": prefix})
	row_set("projects", "id=?", [project_id], {"updated": mochi.time.now()})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "project/update", "project": project_id})

# Object created
def event_object_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	object_id = e.content("id")
	# Only an id in the shape mochi.uid() mints, as the sync batch, the schema
	# parts and object_replicate take: the id keys the row and is the last
	# segment of the links the replica's notifications carry.
	if not identifier(object_id):
		return
	# A colliding global id that already belongs to another project, or to a
	# comment, is a hijack attempt by the sending owner - never let its payload
	# (values, watcher, notification) touch that row. Mirrors insert_schema's
	# foreign_object guard.
	if foreign_object(object_id, project_id):
		return
	class_id = e.content("class")
	if class_id != None and type(class_id) != "string":
		return
	# Skip when the class isn't local yet, or is missing — objects(project,class)
	# FK would otherwise abort the handler and hold the project's stream behind
	# it. Happens when the owner adds a new class (or option-value, etc.) after
	# the subscriber's last sync; resync pulls the canonical schema so future
	# events apply cleanly.
	if not schema_class(project_id, class_id):
		request_resync(project_id)
		return
	version = owner_version(e.content("version"))
	if not mochi.db.exists("select 1 from objects where id=?", object_id):
		# Each column in its type, or its default: one of another type would
		# have the whole row refused (flat) and the object lost.
		parent = e.content("parent")
		object_merge({"id": object_id, "project": project_id, "class": class_id, "number": number(e.content("number")), "parent": parent if type(parent) == "string" else "", "rank": rank_copy(e.content("rank")), "created": number(e.content("created")) or mochi.time.now(), "updated": number(e.content("updated")) or mochi.time.now(), "version": version or 0})
	# Store field values included in the broadcast - only for an object that
	# belongs to this project (the create above no-ops on a pre-existing id,
	# which could be a foreign object), and not over a later change of it that
	# landed first.
	values = e.content("values") or {}
	if type(values) == "dict" and values and mochi.db.exists("select 1 from objects where id=? and project=? and version<=?", object_id, project_id, version or 0):
		for field, value in values.items():
			value_write(project_id, object_id, field, value)
	user = e.content("user") or ""
	# Activity history arrives separately via the activity/log broadcast,
	# so we don't insert a local row here (it would have a different UID
	# from the owner's authoritative row).
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "object/create", "project": project_id, "id": object_id})
	# Auto-watch creator locally (safety net for when forward_to_owner response is lost)
	local_id = e.header("to")
	if user and user == local_id:
		row_merge("watchers", ["object", "user"], {"object": object_id, "user": local_id, "created": number(e.content("created")) or mochi.time.now()})
	# Notify local user about new object
	if local_id and local_id != user:
		project = get_project(project_id)
		if project:
			obj = mochi.db.row("select number, class from objects where id=?", object_id)
			if obj:
				title = get_object_display(project, obj, object_id)
				notify("update/created", object_id, title, mochi.app.label("notifications.body.created"), object_url(project_id, object_id), "update/created:" + object_id, project["name"])

# Object updated
def event_object_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	object_id = e.content("id")
	if not object_id:
		return

	# Skip when the object isn't local yet — the UPDATE would silently
	# no-op, leaving us with stale or missing rows until something else
	# triggers a sync.
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		request_resync(project_id)
		return

	# The owner's version of the object for the change (version_take): one no
	# newer than this copy's, which a later change or a pull has reached, is
	# dropped. The events of one change carry one version, so a copy at it takes
	# them all. From an owner that predates versions, events are ordered by the
	# owner's time instead, an update no newer than the copy's dropped.
	now = mochi.time.now()
	version = owner_version(e.content("version"))
	incoming = str(e.content("updated", "0"))
	if mochi.text.valid(incoming, "integer"):
		incoming = int(incoming)
	else:
		incoming = 0
	local = mochi.db.row("select updated, version from objects where id=? and project=?", object_id, project_id)
	if version != None:
		if local and (local["version"] or 0) > version:
			return
	elif incoming:
		if local and local["updated"] and incoming <= local["updated"]:
			return

	# A class not held here yet, from a class event that has not landed, would
	# fail the write's foreign key and lose the update; the resync brings both.
	class_id = e.content("class")
	if class_id and not mochi.db.exists("select 1 from classes where project=? and id=?", project_id, class_id):
		request_resync(project_id)
		return
	# No rank: an owner sends a move's keys in object/ranks, which checks each,
	# and no owner since that event's introduction has sent one here.
	parent = e.content("parent")
	updates = {"updated": incoming if incoming else now}
	if class_id:
		updates["class"] = class_id
	if parent != None:
		updates["parent"] = parent
	# Guard on project so a subscription to one project can't mutate another's
	# object, and on the version in the same statement, so an answer landing
	# since the read is not undone.
	if version != None:
		updates["version"] = version
		row_set("objects", "id=? and project=? and version<=?", [object_id, project_id, version], updates)
	elif mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		object_set(object_id, updates)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "object/update", "project": project_id, "id": object_id})
	# Notify local user if watching
	if not e.content("sync"):
		user = e.content("user") or ""
		local_id = e.header("to")
		if local_id:
			notify_watchers(object_id, project_id, local_id, user, mochi.app.label("notifications.body.updated"), occurrence(version, incoming))

# owner_time(value) -> int or None: an owner's updated time as an event or an
# answer carries it, an integer or its string; None for anything else.
def owner_time(value):
	value = str(value) if value != None else ""
	return int(value) if mochi.text.valid(value, "integer") else None

# owner_version(value) -> int or None: an object's version as an owner's event
# or answer carries it (version_take), an integer or its string; None from an
# owner that predates versions, whose changes are ordered by its time instead.
def owner_version(value):
	return owner_time(value)

# ranks_apply(project_id, ranks, time=None, answer=False, handle=None) ->
# (whether any, whether one names an object this copy lacks): write the owner's
# keys, a list of {id, rank, version}, to the project's objects they name, with
# the owner's updated time on the one the move changed. An object the owner
# only re-keyed keeps its time. A key no owner mints, one not canonical or past
# RANK_LENGTH, is skipped, as object_replicate takes only a canonical one. An
# entry with its object's version is skipped when the copy's version is past
# it: an answer can land after the broadcast of a later change, a re-key
# included, and would put it back. With answer, the entries of the owner's
# answer to a forwarded move, the version is kept only when it is the next
# after the copy's (answer_claim). An entry from an owner that predates
# versions is skipped when the copy's time for its object is later than the
# owner's for the key, the entry's own or the move's (time).
# The caller pulls the project for an object this copy does not hold, as
# values/update does. Within a transaction (handle) every read and write goes
# through it.
def ranks_apply(project_id, ranks, time=None, answer=False, handle=None):
	database = handle or mochi.db
	if type(ranks) not in ("list", "tuple") or not ranks:
		return False, False
	missing = False
	for r in ranks:
		if type(r) != "dict":
			continue
		obj_id = r.get("id")
		rank = r.get("rank")
		if type(obj_id) != "string" or not obj_id or not rank_valid(rank):
			continue
		local = database.row("select updated, version from objects where id=? and project=?", obj_id, project_id)
		if not local:
			missing = True
			continue
		updated = owner_time(r.get("updated"))
		version = owner_version(r.get("version"))
		changes = {"rank": rank}
		if updated:
			changes["updated"] = updated
		if version != None:
			held = local["version"] or 0
			if held > version:
				continue
			if not answer or held >= version - 1:
				changes["version"] = version
			row_set("objects", "id=? and project=? and version=?", [obj_id, project_id, held], changes, handle)
			continue
		since = updated or time
		if since and (local["updated"] or 0) > since:
			continue
		object_set(obj_id, changes, handle)
	return True, missing

# The keys a move wrote, applied under the same subscription check and websocket
# notice as object/update, each unless this copy holds a later change of its
# object (ranks_apply).
def event_object_ranks(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	applied, missing = ranks_apply(project_id, e.content("ranks"), owner_time(e.content("updated")))
	if missing:
		request_resync(project_id)
	if not applied:
		return
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "object/ranks", "project": project_id})

# Object deleted
def event_object_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	object_id = e.content("id")
	if not object_id:
		return
	# The object must belong to this project before we cascade-delete its
	# children; otherwise a subscribed project's owner could wipe another
	# project's requests/watchers/activity/comments/values/links by naming a
	# foreign object id.
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		return
	# Notify local user before deleting watchers
	user = e.content("user") or ""
	local_id = e.header("to")
	if local_id:
		notify_watchers(object_id, project_id, local_id, user, mochi.app.label("notifications.body.deleted"), "deleted")
	delete_object_local(project_id, object_id)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "object/delete", "project": project_id, "id": object_id})

# Values updated
def event_values_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	object_id = e.content("id")
	if not object_id:
		return
	values = e.content("values")
	if type(values) != "dict" or not values or type(object_id) != "string":
		return
	# Skip when the referenced object isn't local yet. The values.object FK
	# would otherwise abort the handler and the update would be lost
	# forever (the owner has no idea we couldn't apply it). request_resync
	# pulls the canonical schema so we converge on the next event.
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		request_resync(project_id)
		return
	# The owner's time for the change, as object/update and object/ranks carry
	# it: this server's own would run ahead of the owner's after a change that
	# wrote no key. An owner that predates sending it leaves the copy's time as
	# it was. With the object's version, the values are written only when the
	# copy's is not past it (event_object_update), the version kept with them in
	# one transaction, so an answer landing beside them does not interleave.
	updated = owner_time(e.content("updated"))
	version = owner_version(e.content("version"))
	handle = mochi.db.transaction() if version != None else None
	if handle:
		changes = {"version": version}
		if updated:
			changes["updated"] = updated
		row_set("objects", "id=? and project=? and version<=?", [object_id, project_id, version], changes, handle)
		if not handle.exists("select 1 from objects where id=? and project=? and version=?", object_id, project_id, version):
			handle.rollback()
			return
	for field in values:
		value_write(project_id, object_id, field, values[field], handle)
	if handle:
		handle.commit()
	elif updated and mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		object_set(object_id, {"updated": updated})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "values/update", "project": project_id, "id": object_id})
	# Notify local user if watching
	if not e.content("sync"):
		user = e.content("user") or ""
		local_id = e.header("to")
		if local_id:
			# Check for assignment notification first
			assigned = False
			obj_row = mochi.db.row("select class from objects where id=? and project=?", object_id, project_id)
			if obj_row:
				for field in values:
					if str(values[field]) == local_id:
						field_row = mochi.db.row(
							"select fieldtype from fields where project=? and class=? and id=?",
							project_id, obj_row["class"], field)
						if field_row and field_row["fieldtype"] == "user":
							assigned = True
							notify_assigned(project_id, object_id, local_id, occurrence(version, updated))
							# Auto-watch on assignment
							row_merge("watchers", ["object", "user"], {"object": object_id, "user": local_id, "created": mochi.time.now()})
			if not assigned:
				notify_watchers(object_id, project_id, local_id, user, mochi.app.label("notifications.body.updated"), occurrence(version, updated))

# Activity row replicated from owner — insert with the same UID so the
# activity table converges across hosts. If the referenced object isn't
# local yet (out-of-order delivery) we resync; the fresh schema pulls in
# both the missing object and its activity history together.
def event_activity_log(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	activity_id = e.content("id")
	object_id = e.content("object")
	# Each column is reduced to its type before it is bound: a list is spread
	# over the placeholders after it, so an id that is one would bind its second
	# entry as the object, another project's.
	if not identifier(activity_id) or type(object_id) != "string" or not object_id:
		return
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		request_resync(project_id)
		return
	created = e.content("created")
	if not mochi.text.valid(str(created), "integer"):
		created = mochi.time.now()
	else:
		created = int(created)
	mochi.db.execute(
		"insert or ignore into activity (id, object, user, action, field, oldvalue, newvalue, created) values (?, ?, ?, ?, ?, ?, ?, ?)",
		activity_id, object_id, text(e.content("user")),
		text(e.content("action")), text(e.content("field")),
		text(e.content("oldvalue")), text(e.content("newvalue")),
		created
	)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "activity/log", "project": project_id, "object": object_id})

# Comment submitted by remote subscriber (fire-and-forget)
def event_comment_submit(e):
	project_id = e.header("to")
	project = mochi.db.row("select * from projects where id=? and owner=1", project_id)
	if not project:
		return
	sender = e.header("from")
	# An unsigned frame has no sender. Core builds the subject list for "" as
	# just "*", which a public project grants, so it must not reach the check.
	if not sender or not check_project_access(sender, project_id, "comment"):
		return
	comment_id = e.content("id")
	object_id = e.content("object")
	# The submitter minted the id with mochi.uid on its host; anything else is
	# a hand-built frame, and the id becomes a primary key and a URL segment.
	if not identifier(comment_id):
		return
	if type(object_id) != "string" or not object_id:
		return
	if not mochi.db.row("select id from objects where id=? and project=?", object_id, project_id):
		return
	parent = e.content("parent") or ""
	content = e.content("content") or ""
	name = e.content("name") or ""
	if type(parent) != "string" or type(content) != "string" or type(name) != "string":
		return
	# The HTTP path and do_comment_create both cap the content; this one had
	# no ceiling but core's frame, and whatever lands here fans out to every
	# replica.
	if not content.strip() or check_length(content, 50000):
		return
	if name and not mochi.text.valid(name, "display"):
		name = ""
	# A parent on another object's thread is stored, broadcast, and rendered
	# nowhere; the HTTP path refuses it and so does this one.
	if parent and not mochi.db.exists("select 1 from comments where id=? and object=?", parent, object_id):
		return
	now = mochi.time.now()
	# The submitter wrote its optimistic row on its own clock and is excluded
	# from the fan-out, so adopt its timestamp when the clocks roughly agree:
	# every host then orders the thread the same way and exports match.
	claimed = e.content("created")
	if type(claimed) == "int" and claimed <= now + 300 and claimed >= now - 300:
		now = claimed
	# The id is the sender's choice, so it must be one no row holds: an object's
	# or another comment's, in any project, would make this comment that row
	# and its attachments this comment's. The one row it may name is this
	# sender's own comment on this object: a redelivery after a failure past
	# the insert, which carries on with what follows rather than leave the
	# comment unannounced.
	landed = mochi.db.row("select object, author, parent, name, content, created from comments where id=?", comment_id)
	if landed:
		if landed["object"] != object_id or landed["author"] != sender:
			return
		# The redelivery carries on with the comment as it landed, not as this
		# frame words it: told to watchers and read for mentions, the frame's
		# text would name people the stored comment never named and rewrite the
		# notices its first delivery sent.
		parent = landed["parent"]
		name = landed["name"]
		content = landed["content"]
	elif identifier_held(comment_id):
		return
	else:
		comment_merge({"id": comment_id, "object": object_id, "parent": parent, "author": sender, "name": name, "content": content.strip(), "created": now, "edited": 0})
	# Store the submission's attachment metadata and take the bytes in from
	# the sender now, while it is online; a pull that fails heals on serve.
	attachments = e.content("attachments") or []
	if attachments:
		attachment_accept(attachments, sender, comment_id, project_id, kind="comment")
	object_set(object_id, {"updated": now})
	log_activity(object_id, sender, "commented")
	row_merge("watchers", ["object", "user"], {"object": object_id, "user": sender, "created": now})
	# Send WebSocket notification to owner for real-time UI updates
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "comment/create", "project": project_id, "object": object_id})
	# Broadcast to all subscribers with attachment metadata
	comment_event = {
		"project": project_id, "object": object_id, "id": comment_id,
		"parent": parent, "author": sender, "name": name,
		"content": content.strip(), "created": landed["created"] if landed else now, "user": sender
	}
	if attachments:
		comment_event["attachments"] = attachments
	broadcast_event(project_id, "comment/create", comment_event, exclude=sender)
	# Notify watchers
	owner_id = get_owner_identity(project_id)
	notify_watchers(object_id, project_id, owner_id, sender, comment_body(name, content), "comment:" + comment_id)
	# A member's comment can name someone too, as the owner's can, by the ids
	# its client lists where it lists them.
	notify_mentions(object_id, project_id, content, sender, name, comment_id, mentions_input(e.content("mentions")), landed != None)

# Attachment metadata received from owner
def event_attachment_add(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	object_id = e.content("object")
	attachments = e.content("attachments") or []
	# Only attach to an object that belongs to this project.
	if attachments and object_id and mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		attachment_store(attachments, e.header("from"), object_id)  # attachment-ok: verify_subscription holds the sender to the project, and the object is the project's
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "attachment/create", "project": project_id, "object": object_id})

# Attachment removed by owner
def event_attachment_remove(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	attachment_id = e.content("attachment")
	# Bind the attachment to an object/comment in this project before deleting
	# so a colliding id can't reach another project's attachment.
	if attachment_id and attachment_in_project(attachment_id, project_id):
		attachment_delete(attachment_id)  # attachment-ok: verify_subscription holds the sender to the project, and the attachment is bound to it
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "attachment/delete", "project": project_id, "attachment": attachment_id})

# Comment created
def event_comment_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	comment_id = e.content("id")
	object_id = e.content("object") or ""
	# The owner chose the id: one an object holds, or one of another project's
	# comments, is refused.
	if type(comment_id) != "string" or not comment_id or foreign_comment(comment_id, project_id):
		return
	# Skip when the comment's object isn't local yet — comments.object FK
	# would otherwise abort the handler and the comment would be lost.
	if type(object_id) != "string" or not object_id or not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		request_resync(project_id)
		return
	if not mochi.db.exists("select 1 from comments where id=?", comment_id):
		# A parent that is the comment itself, or anything but a comment of the
		# same object, is refused, as the owner refuses it; one not held yet,
		# delivered out of order, comes with the resync.
		parent = comment_parent(comment_id, object_id, e.content("parent") or "")
		if parent == None:
			return
		if parent == False:
			request_resync(project_id)
			return
		comment_merge({"id": comment_id, "object": object_id, "parent": parent, "author": text(e.content("author")), "name": text(e.content("name")), "content": text(e.content("content")), "created": number(e.content("created")) or mochi.time.now(), "edited": 0})
	# The object was checked against this project; the id was not. Without this
	# the owner of a project we subscribe to names a comment in a different
	# project, and its attachments then resolve to bytes held by that owner.
	if not comment_bound(comment_id, object_id):
		return
	# Store attachment metadata from the event
	attachments = e.content("attachments") or []
	if attachments:
		attachment_store(attachments, e.header("from"), comment_id, kind="comment")  # attachment-ok: verify_subscription holds the sender to the project, and comment_bound binds the comment to its object
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "comment/create", "project": project_id, "object": e.content("object")})
	# Auto-watch commenter and notify local user if watching
	if not e.content("sync"):
		user = e.content("user") or ""
		local_id = e.header("to")
		object_id = e.content("object")
		if object_id and local_id:
			# Auto-watch commenter locally (safety net for when forward_to_owner response is lost)
			if user and user == local_id:
				row_merge("watchers", ["object", "user"], {"object": object_id, "user": local_id, "created": number(e.content("created")) or mochi.time.now()})
			notify_watchers(object_id, project_id, local_id, user, comment_body(text(e.content("name")), text(e.content("content"))), "comment:" + comment_id)

# The object a comment belongs to, so a comment push can name it - the
# detail sheet filters pushes on the object it shows.
def comment_object(comment_id):
	row = mochi.db.row("select object from comments where id=?", comment_id)
	return row["object"] if row else ""

# Comment updated
def event_comment_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	comment_id = e.content("id")
	if not comment_id:
		return
	# Skip unless the comment's object belongs to THIS project - without the
	# object join a subscribed project's owner could overwrite any comment in any
	# project by id. (Also skips when not local yet; request_resync fills it in.)
	if not mochi.db.exists("select 1 from comments c join objects o on c.object=o.id where c.id=? and o.project=?", comment_id, project_id):
		request_resync(project_id)
		return
	content = e.content("content")
	if content:
		comment_set(comment_id, {"content": content, "edited": mochi.time.now()})
	# The attachments the comment holds now, where the edit changed them: the
	# owner holds them, so a copy here it no longer lists goes, and one it
	# lists that is not here yet is taken in.
	rows = e.content("attachments")
	if type(rows) in ("list", "tuple"):
		held = [att["id"] for att in attachment_list(comment_id, project_id, "comment") or []]
		listed = [row["id"] for row in rows if type(row) == "dict" and attachment_identifier(row.get("id"))]
		for id in held:
			if id not in listed:
				attachment_delete(id)  # attachment-ok: verify_subscription holds the sender to the project, and the comment is bound to it above
		arrived = [row for row in rows if type(row) == "dict" and row.get("id") in listed and row["id"] not in held]
		if arrived:
			attachment_store(arrived, e.header("from"), comment_id, kind="comment")  # attachment-ok: as above
	object_id = comment_object(comment_id)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "comment/update", "project": project_id, "object": object_id, "id": comment_id})

# Comment deleted
def event_comment_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	comment_id = e.content("id")
	if not comment_id:
		return
	object_id = comment_object(comment_id)
	delete_comment_tree(comment_id, project_id)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "comment/delete", "project": project_id, "object": object_id, "id": comment_id})

# Link created
def event_link_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	source = text(e.content("source"))
	target = text(e.content("target"))
	# Skip when either endpoint isn't local yet — links FKs would abort.
	if not source or not target:
		return
	linktype = e.content("linktype")
	# Only the three types the validators accept reach the table: a row under
	# any other value could never be matched by a delete or shown by a client.
	if linktype not in ["blocks", "relates", "duplicates"]:
		return
	if not mochi.db.exists("select 1 from objects where id=? and project=?", source, project_id) or \
		not mochi.db.exists("select 1 from objects where id=? and project=?", target, project_id):
		request_resync(project_id)
		return
	row_merge("links", ["source", "target", "linktype"], {"project": project_id, "source": source, "target": target, "linktype": linktype, "created": number(e.content("created")) or mochi.time.now()})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "link/create", "project": project_id})
	# Notify local user if watching
	if not e.content("sync"):
		user = e.content("user") or ""
		local_id = e.header("to")
		source = e.content("source")
		if source and local_id:
			notify_watchers(source, project_id, local_id, user, mochi.app.label("notifications.body.link_added"), link_change("link", target, linktype, number(e.content("created"))))

# Link deleted
def event_link_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	row_remove("links", "project=? and source=? and target=? and linktype=?", [project_id, e.content("source") or "", e.content("target") or "", e.content("linktype") or "related"])
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "link/delete", "project": project_id})

# View created
def event_view_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	view_id = e.content("id")
	if not view_id:
		return
	# Each attribute a string, the field and class lists comma-joined, the rank
	# a whole number: anything else is the wrong shape, and the view waits for
	# a resync rather than ending the handler part-way.
	if not view_shape(e):
		request_resync(project_id)
		return
	row_merge("views", ["project", "id"], {"project": project_id, "id": view_id, "name": e.content("name") or "", "viewtype": e.content("viewtype") or "board", "filter": e.content("filter") or "", "columns": e.content("columns") or "", "rows": e.content("rows") or "", "sort": e.content("sort") or "", "direction": e.content("direction") or "asc", "rank": e.content("rank") or 0, "border": e.content("border") or "", "show": view_show(e.content("show")) or ""})
	# Sync view fields
	fields_csv = e.content("fields") or ""
	if fields_csv:
		rank = 0
		for field_id in fields_csv.split(","):
			if field_id:
				row_merge("view_fields", ["project", "view", "field"], {"project": project_id, "view": view_id, "field": field_id, "rank": rank})
				rank += 1
	# Sync view classes, each one the replica holds (view_classes' foreign key)
	classes_csv = e.content("classes") or ""
	if classes_csv:
		for class_id in classes_csv.split(","):
			if schema_class(project_id, class_id):
				row_merge("view_classes", ["project", "view", "class"], {"project": project_id, "view": view_id, "class": class_id})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "view/create", "project": project_id, "id": view_id})

# view_shape(e) -> whether a view/create or view/update carries each attribute
# it has in its type: text, the field and class lists comma-joined, and the
# rank a whole number.
def view_shape(e):
	for key in ["name", "viewtype", "filter", "columns", "rows", "sort", "direction", "border", "fields", "classes", "show"]:
		value = e.content(key)
		if value != None and type(value) != "string":
			return False
	rank = e.content("rank")
	return rank == None or type(rank) == "int"

# View updated
def event_view_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	view_id = e.content("id")
	if not view_id:
		return
	if not view_shape(e):
		request_resync(project_id)
		return
	rank = e.content("rank")
	if rank != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"rank": rank})
	name = e.content("name")
	viewtype = e.content("viewtype")
	filter_val = e.content("filter")
	columns = e.content("columns")
	rows = e.content("rows")
	sort = e.content("sort")
	direction = e.content("direction")
	if name:
		row_set("views", "id=? and project=?", [view_id, project_id], {"name": name})
	if viewtype:
		row_set("views", "id=? and project=?", [view_id, project_id], {"viewtype": viewtype})
	if filter_val != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"filter": filter_val})
	if columns != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"columns": columns})
	if rows != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"rows": rows})
	if sort != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"sort": sort})
	if direction != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"direction": direction})
	border = e.content("border")
	if border != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"border": border})
	show = e.content("show")
	if show != None:
		row_set("views", "id=? and project=?", [view_id, project_id], {"show": view_show(show) or ""})
	# Sync view fields if provided
	fields_csv = e.content("fields")
	if fields_csv != None:
		row_remove("view_fields", "project=? and view=?", [project_id, view_id])
		rank = 0
		for field_id in fields_csv.split(","):
			if field_id:
				row_merge("view_fields", ["project", "view", "field"], {"project": project_id, "view": view_id, "field": field_id, "rank": rank})
				rank += 1
	# Sync view classes if provided
	classes_csv = e.content("classes")
	if classes_csv != None:
		row_remove("view_classes", "project=? and view=?", [project_id, view_id])
		for class_id in classes_csv.split(","):
			if schema_class(project_id, class_id):
				row_merge("view_classes", ["project", "view", "class"], {"project": project_id, "view": view_id, "class": class_id})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "view/update", "project": project_id, "id": view_id})

# View deleted
def event_view_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	view_id = e.content("id")
	if not view_id:
		return
	if type(view_id) != "string":
		return
	view_remove(project_id, view_id)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "view/delete", "project": project_id, "id": view_id})

# Type created
def event_class_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("id")
	if not class_id:
		return
	row_merge("classes", ["project", "id"], {"id": class_id, "project": project_id, "name": e.content("name") or "", "rank": e.content("rank") or 0, "requests": e.content("requests") or "", "title": e.content("title") or ""})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "class/create", "project": project_id, "id": class_id})

# Type updated
def event_class_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("id")
	if not class_id:
		return
	name = e.content("name")
	if name != None:
		row_set("classes", "id=? and project=?", [class_id, project_id], {"name": name})
	requests = e.content("requests")
	if requests != None:
		row_set("classes", "id=? and project=?", [class_id, project_id], {"requests": requests})
	title = e.content("title")
	if title != None:
		row_set("classes", "id=? and project=?", [class_id, project_id], {"title": title})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "class/update", "project": project_id, "id": class_id})

# Class deleted
def event_class_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("id")
	if not class_id:
		return
	row_remove("options", "project=? and class=?", [project_id, class_id])
	row_remove("fields", "project=? and class=?", [project_id, class_id])
	row_remove("view_classes", "project=? and class=?", [project_id, class_id])
	row_remove("hierarchy", "project=? and class=?", [project_id, class_id])
	row_remove("hierarchy", "project=? and parent=?", [project_id, class_id])
	row_remove("classes", "id=? and project=?", [class_id, project_id])
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "class/delete", "project": project_id, "id": class_id})

# Hierarchy set
def event_hierarchy_set(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("class")
	parents = e.content("parents")
	if not class_id:
		return
	# The rules hang off a class the replica holds (their foreign key); one not
	# held yet comes with a pull.
	if not schema_class(project_id, class_id):
		request_resync(project_id)
		return
	# A list, whose every entry is "" (a top-level object) or a class the
	# replica holds. Anything else - a string would raise when iterated - is
	# the wrong shape, and the class keeps its rules until a resync.
	if parents != None and type(parents) not in ("list", "tuple"):
		request_resync(project_id)
		return
	# Clear existing hierarchy for this class
	row_remove("hierarchy", "project=? and class=?", [project_id, class_id])
	# Insert new parents
	for parent in sequence(parents):
		if parent == "" or schema_class(project_id, parent):
			row_merge("hierarchy", ["project", "class", "parent"], {"project": project_id, "class": class_id, "parent": parent})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "hierarchy/set", "project": project_id, "class": class_id})

# Field created
def event_field_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	# Written as a sync's fields are (field_row, field_write): a field that
	# becomes a user field keeps only values that are entity ids.
	field = {}
	for name in FIELD_COLUMNS:
		if e.content(name) != None:
			field[name] = e.content(name)
	row = field_row(project_id, field)
	if not row or not row["id"]:
		return
	if not schema_class(project_id, row["class"]):
		request_resync(project_id)
		return
	field_write(project_id, row)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "field/create", "project": project_id, "class": e.content("class"), "id": e.content("id")})

# Field updated
def event_field_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("class")
	field_id = e.content("id")
	if type(class_id) != "string" or not class_id or type(field_id) != "string" or not field_id:
		return
	# Handle field ID rename: previous is the id the field had, a string, and
	# the new id one the replica does not hold, as the owner's own rename
	# requires; a rename onto a held field would fail on the fields key.
	previous = e.content("previous")
	if type(previous) == "string" and not mochi.db.exists("select 1 from fields where project=? and class=? and id=?", project_id, class_id, field_id):
		handle = mochi.db.transaction()
		field_rename(project_id, class_id, previous, field_id, handle)
		handle.commit()
	# The rename has already happened, so attribute changes address the new id.
	# Each attribute the event carries in its type (FIELD_TEXT, FIELD_NUMBER) is
	# written; one of another type is skipped. The type is not among them: a
	# field keeps the type it was created with.
	updates = {}
	for name in FIELD_TEXT:
		value = e.content(name)
		if name != "fieldtype" and type(value) == "string" and len(value) <= 1000:
			updates[name] = value
	for name in FIELD_NUMBER:
		value = e.content(name)
		if type(value) == "float" and value >= 0 and value < 1000000000 and value == int(value):
			value = int(value)
		if name != "rank" and type(value) == "int" and value >= 0 and value < 1000000000:
			updates[name] = value
	if updates:
		row_set("fields", "project=? and class=? and id=?", [project_id, class_id, field_id], updates)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "field/update", "project": project_id, "class": class_id, "id": field_id})

# Field deleted
def event_field_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("class")
	field_id = e.content("id")
	if type(class_id) != "string" or not class_id or type(field_id) != "string" or not field_id:
		return
	handle = mochi.db.transaction()
	field_remove(project_id, class_id, field_id, handle)
	handle.commit()
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "field/delete", "project": project_id, "class": class_id, "id": field_id})

# Field reorder
def event_field_reorder(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("class")
	# A list of ids: anything else reorders nothing (sequence), and an entry
	# that is not an id is one row_set refuses.
	order = sequence(e.content("order"))
	if not class_id or not order:
		return
	for i, field_id in enumerate(order):
		row_set("fields", "project=? and class=? and id=?", [project_id, class_id, field_id], {"rank": i})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "field/reorder", "project": project_id, "class": class_id})

# View reordered. Mirrors event_field_reorder.
def event_view_reorder(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	order = sequence(e.content("order"))
	if not order:
		return
	for i, view_id in enumerate(order):
		row_set("views", "project=? and id=?", [project_id, view_id], {"rank": i})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "view/reorder", "project": project_id})

# Option created
def event_option_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = text(e.content("class"))
	field_id = text(e.content("field"))
	option_id = text(e.content("id"))
	if not class_id or not field_id or not option_id:
		return
	# The option's field must be held (the row's foreign key): a field the
	# replica does not hold yet comes with a pull, where writing the option
	# would end the handler and hold every later event behind it.
	if not mochi.db.exists("select 1 from fields where project=? and class=? and id=?", project_id, class_id, field_id):
		request_resync(project_id)
		return
	row_merge("options", ["project", "class", "field", "id"], {"project": project_id, "class": class_id, "field": field_id, "id": option_id, "name": text(e.content("name")), "colour": text(e.content("colour")) or "#94a3b8", "icon": text(e.content("icon")), "rank": number(e.content("rank"))})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "option/create", "project": project_id})

# Option updated
def event_option_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("class")
	field_id = e.content("field")
	option_id = e.content("id")
	if not class_id or not field_id or not option_id:
		return
	name = e.content("name")
	colour = e.content("colour")
	icon = e.content("icon")
	if name != None:
		row_set("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id], {"name": name})
	if colour != None:
		row_set("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id], {"colour": colour})
	if icon != None:
		row_set("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id], {"icon": icon})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "option/update", "project": project_id})

# Option deleted
def event_option_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("class")
	field_id = e.content("field")
	option_id = e.content("id")
	if not class_id or not field_id or not option_id:
		return
	row_remove("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id])
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "option/delete", "project": project_id})

# Option reorder
def event_option_reorder(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	class_id = e.content("class")
	field_id = e.content("field")
	order = sequence(e.content("order"))
	if not class_id or not field_id or not order:
		return
	for i, option_id in enumerate(order):
		row_set("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id], {"rank": i})
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "option/reorder", "project": project_id})

# ============================================================================
# Request Actions
# ============================================================================

# List requests for an object
def action_request_list(a):

	project_id, project = require_project(a)
	if not project_id:
		return

	object_id = a.input("object")
	if not object_id:
		a.error.label(400, "errors.object_id_required")
		return

	# Bind the object to the project require_project authorized, as every other
	# list action does. Without it the query filters on object alone, and under a
	# domain route - where mochi.db reads the ROUTE OWNER's database rather than
	# the caller's - a visitor with view on one project reads merge requests from
	# all of that owner's projects. 404, not 403, so the reply does not confirm
	# the object exists elsewhere.
	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		a.error.label(404, "errors.object_not_found")
		return

	type = a.input("type") or ""
	if type:
		requests = mochi.db.rows("select " + REQUEST_COLUMNS + " from requests where object=? and type=?", object_id, type) or []
	else:
		requests = mochi.db.rows("select " + REQUEST_COLUMNS + " from requests where object=?", object_id) or []
	return {"data": {"requests": requests}}

# Create a request on an object
def action_request_create(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "object": a.input("object"), "type": a.input("type") or "merge"}
	for key in ["repository", "source", "target", "title", "description"]:
		params[key] = a.input(key) or ""
	params["draft"] = a.input("draft") or "0"
	# The repository is one of this user's own, chosen from their list, so its
	# name is known here, where the owner may not hold it.
	params["name"] = repository_name(params["repository"])
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "request/create", params)

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_request_create(project_id, project, params, a.user.identity.id))

# Update a request
def action_request_update(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "object": a.input("object"), "request": a.input("request")}
	for k in ["repository", "source", "target", "status", "title", "description", "draft"]:
		if a.input(k) != None:
			params[k] = a.input(k)
	if type(params.get("repository")) == "string":
		params["name"] = repository_name(params["repository"])

	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "request/update", params)

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_request_update(project_id, project, params, a.user.identity.id))

# Delete a request
def action_request_delete(a):

	project_id = resolve_project(a)
	if not project_id:
		a.error.label(400, "errors.project_id_required")
		return

	project = get_project(project_id)
	if not project:
		a.error.label(404, "errors.project_not_found")
		return

	params = {"project": project_id, "object": a.input("object"), "request": a.input("request")}
	if project["owner"] != 1:
		return forward_to_owner(a, project_id, "request/delete", params)

	if not check_project_access(a.user.identity.id, project_id, "write"):
		a.error.label(403, "errors.access_denied")
		return

	return respond(a, do_request_delete(project_id, project, params, a.user.identity.id))

# ============================================================================
# Diff View Preference
# ============================================================================

# Get diff view preference (unified or split)
def action_diff_preference_get(a):
	value = a.user.preference.get("diff_view")
	style = value if value else "unified"
	return {"data": {"style": style}}

# Set diff view preference
def action_diff_preference_set(a):
	style = a.input("style")
	if style not in ("unified", "split"):
		a.error.label(400, "errors.invalid_style")
		return
	a.user.preference.set("diff_view", style)
	return {"data": {"style": style}}

# ============================================================================
# Request P2P Events
# ============================================================================

# request_row(project_id, req, now) -> a merge request the owner sent (a
# request/create event's, or a schema pull's), as the requests row a replica
# writes, or None. It is reduced field by field before any of it is bound: a
# value of another type, or a null in a not null column, would abort the
# handler and hold every later change of the project behind it. Its object must
# be in this project, and its id must not already belong to another project's
# request (a colliding id would reassign it).
def request_row(project_id, req, now):
	if type(req) != "dict":
		return None
	request_id = req.get("id")
	robj = req.get("object")
	if not identifier(request_id) or not identifier(robj):
		return None
	if not mochi.db.exists("select 1 from objects where id=? and project=?", robj, project_id):
		return None
	if foreign_request(request_id, project_id):
		return None
	status = req.get("status")
	return {"id": request_id, "object": robj, "type": text(req.get("type")) or "merge", "repository": text(req.get("repository")), "source": text(req.get("source")), "target": text(req.get("target")), "status": status if type(status) == "string" and status in REQUEST_STATUSES else "open", "title": text(req.get("title")), "description": text(req.get("description")), "draft": 1 if number(req.get("draft")) else 0, "created": number(req.get("created")) or now, "updated": number(req.get("updated")) or now, "name": request_name(req.get("name"))}

# Request created remotely
def event_request_create(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	row = request_row(project_id, e.content("request"), mochi.time.now())
	if not row:
		return
	row_merge("requests", ["id"], row)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "request/create", "project": project_id, "request": row})

# Request updated remotely
def event_request_update(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	req = e.content("request")
	# Reduced as event_request_create's: only the fields the event carries, each
	# in its column's type, are written, and a status only when it is one a
	# request may have, so an owner that leaves one out keeps the copy's own.
	if type(req) != "dict":
		return
	request_id = req.get("id")
	if not identifier(request_id):
		return
	# Only update a request whose object belongs to this project.
	if not mochi.db.exists("select 1 from requests r join objects o on r.object=o.id where r.id=? and o.project=?", request_id, project_id):
		return
	updates = {}
	for key in ["repository", "source", "target", "title", "description"]:
		value = req.get(key)
		if type(value) == "string":
			updates[key] = value
	status = req.get("status")
	if type(status) == "string" and status in REQUEST_STATUSES:
		updates["status"] = status
	draft = number(req.get("draft"), None)
	if draft != None:
		updates["draft"] = 1 if draft else 0
	if "name" in req:
		updates["name"] = request_name(req.get("name"))
	updates["updated"] = number(req.get("updated")) or mochi.time.now()
	row_set("requests", "id=?", [request_id], updates)
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "request/update", "project": project_id, "request": dict(updates, id=request_id)})

# Request deleted remotely
def event_request_delete(e):
	project_id = verify_subscription(e)
	if not project_id:
		return
	request_id = e.content("id")
	if not identifier(request_id):
		return
	# Only delete a request whose object belongs to this project.
	if not mochi.db.exists("select 1 from requests r join objects o on r.object=o.id where r.id=? and o.project=?", request_id, project_id):
		return
	row_remove("requests", "id=?", [request_id])
	fp = mochi.entity.fingerprint(project_id)
	if fp:
		mochi.websocket.write(fp, {"type": "request/delete", "project": project_id, "id": request_id, "object": e.content("object")})

# ============================================================================
# Remote Request Handling (P2P request-response for subscriber actions)
# ============================================================================

# Required access level for each forwarded action
REQUEST_LEVELS = {
	"comment/create": "comment", "comment/update": "comment", "comment/delete": "comment",
	"object/create": "write", "object/update": "write", "object/delete": "write",
	"object/move": "write", "value/set": "write",
	"link/create": "write", "link/delete": "write",
	"attachment/delete": "write", "attachment/copy": "write",
	"request/create": "write", "request/update": "write", "request/delete": "write",
	"request/merged": "write",
	"class/create": "design", "class/update": "design", "class/delete": "design",
	"field/create": "design", "field/update": "design", "field/delete": "design",
	"field/reorder": "design",
	"option/create": "design", "option/update": "design", "option/delete": "design",
	"option/reorder": "design",
	"hierarchy/set": "design",
	"view/create": "design", "view/update": "design", "view/delete": "design",
	"view/reorder": "design",
}

# Allowed request statuses. A request is created "open" and moves to "merged";
# reject anything else so arbitrary strings can't be stored and surfaced raw.
REQUEST_STATUSES = ("open", "merged")

# The status a request/update may set. "merged" is recorded by the merge that
# completes the request (request_merged, request/merged), never asked for on
# its own, so no request reads merged with no merge done.
REQUEST_SETTABLE = ("open",)

# The keys of a forwarded action's params that name a row, each text or absent
# (event_request).
REQUEST_IDENTIFIERS = ("project", "object", "parent", "target", "comment", "attachment", "request", "class", "field", "option", "view")

# A request's columns, as the client, the events and the answers carry it.
REQUEST_COLUMNS = "id, object, type, repository, source, target, status, title, description, draft, created, updated, name"

# Handle incoming request from a subscriber
def event_request(e):
	requester = e.header("from")
	if not requester:
		e.stream.write({"error": "errors.access_denied", "code": 401})
		return
	action = e.content("action")
	params = e.content("params") or {}
	# params is read with .get throughout and action is a dict key; a list or
	# a string here aborts the handler before the access check, so any peer
	# at all could crash it.
	if type(params) != "dict" or type(action) != "string":
		e.stream.write({"error": "errors.invalid_data", "code": 400})
		return
	# Every key naming a row is text or absent, judged once here for every
	# helper: core refuses a list bound beside other parameters, so a peer's
	# array would end the handler with an error rather than a refusal.
	for key in REQUEST_IDENTIFIERS:
		if params.get(key) != None and type(params.get(key)) != "string":
			e.stream.write({"error": "errors.invalid_value", "code": 400})
			return
	# Authorship and ownership are governed by the authenticated P2P sender, not
	# a content-supplied id: a content "_user" is spoofable and would let a peer
	# post as, or edit/delete the comments of, another user.
	user_id = requester
	user_name = e.content("name") or ""
	if type(user_name) != "string" or not mochi.text.valid(user_name, "display"):
		user_name = ""

	project_id = params.get("project")
	if not project_id:
		e.stream.write({"error": "errors.project_id_required", "code": 400})
		return

	project = mochi.db.row("select * from projects where id=? and owner=1", project_id)
	if not project:
		e.stream.write({"error": "errors.project_not_found", "code": 404})
		return

	level = REQUEST_LEVELS.get(action)
	if not level:
		e.stream.write({"error": "errors.unknown_action", "code": 400})
		return

	if not check_project_access(requester, project_id, level):
		e.stream.write({"error": "errors.access_denied", "code": 403})
		return

	# Dispatch to handler
	if action == "comment/create":
		result = do_comment_create(project_id, project, params, user_id, user_name)
	elif action == "comment/update":
		result = do_comment_update(project_id, project, params, user_id)
	elif action == "comment/delete":
		result = do_comment_delete(project_id, project, params, user_id)
	elif action == "object/create":
		result = do_object_create(project_id, project, params, user_id)
	elif action == "object/update":
		result = do_object_update(project_id, project, params, user_id)
	elif action == "object/delete":
		result = do_object_delete(project_id, project, params, user_id)
	elif action == "object/move":
		result = do_object_move(project_id, project, params, user_id)
	elif action == "value/set":
		result = do_value_set(project_id, project, params, user_id)
	elif action == "link/create":
		result = do_link_create(project_id, project, params, user_id)
	elif action == "link/delete":
		result = do_link_delete(project_id, project, params, user_id)
	elif action == "attachment/delete":
		result = do_attachment_delete(project_id, project, params, user_id)
	elif action == "attachment/copy":
		result = do_attachment_copy(project_id, project, params, user_id)
	elif action == "request/create":
		result = do_request_create(project_id, project, params, user_id)
	elif action == "request/update":
		result = do_request_update(project_id, project, params, user_id)
	elif action == "request/delete":
		result = do_request_delete(project_id, project, params, user_id)
	elif action == "request/merged":
		result = do_request_merged(project_id, project, params, user_id)
	elif action == "class/create":
		result = do_class_create(project_id, project, params)
	elif action == "class/update":
		result = do_class_update(project_id, project, params)
	elif action == "class/delete":
		result = do_class_delete(project_id, project, params)
	elif action == "field/create":
		result = do_field_create(project_id, project, params)
	elif action == "field/update":
		result = do_field_update(project_id, project, params)
	elif action == "field/delete":
		result = do_field_delete(project_id, project, params)
	elif action == "field/reorder":
		result = do_field_reorder(project_id, project, params)
	elif action == "option/create":
		result = do_option_create(project_id, project, params)
	elif action == "option/update":
		result = do_option_update(project_id, project, params)
	elif action == "option/delete":
		result = do_option_delete(project_id, project, params)
	elif action == "option/reorder":
		result = do_option_reorder(project_id, project, params)
	elif action == "hierarchy/set":
		result = do_hierarchy_set(project_id, project, params)
	elif action == "view/create":
		result = do_view_create(project_id, project, params)
	elif action == "view/update":
		result = do_view_update(project_id, project, params)
	elif action == "view/delete":
		result = do_view_delete(project_id, project, params)
	elif action == "view/reorder":
		result = do_view_reorder(project_id, project, params)
	else:
		result = {"error": "errors.not_implemented", "code": 501}

	e.stream.write(answer_apply(result, answer_altered(action)))

# answer_altered(action) -> how a test has the owner's answer to a forwarded
# action differ from its true one, as a hostile or broken owner's, or one from
# before answers named what they wrote, may: the fault point "fail/answer", a
# JSON object keyed by action, each a change answer_apply makes. {} where none
# is set.
def answer_altered(action):
	change = development_json("fail/answer").get(action) if type(action) == "string" else None
	return change if type(change) == "dict" else {}

# answer_apply(answer, change) -> answer as change has it: the keys in "omit"
# left out, as an owner from before answers named what they wrote; those in
# "set" given; and the rows in "add" appended to the list of each key.
def answer_apply(answer, change):
	if not change or type(answer) != "dict":
		return answer
	answer = dict(answer)
	for key in sequence(change.get("omit")):
		answer.pop(key, None)
	if type(change.get("set")) == "dict":
		answer.update(change["set"])
	if type(change.get("add")) == "dict":
		for key, rows in change["add"].items():
			answer[key] = list(sequence(answer.get(key))) + list(sequence(rows))
	return answer

# Check a user's access level for a project. The checked identity is the
# authenticated P2P sender only - honouring a content-supplied user would let
# any peer probe another identity's access levels.
def event_access_check(e):
	project_id = e.header("to")
	user_id = e.header("from")
	result = {}
	for op in ["design", "write", "comment", "view"]:
		result[op] = check_project_access(user_id, project_id, op)
	e.stream.write(result)

# ============================================================================
# Remote Request Do Helpers (shared by action handlers and event_request)
# ============================================================================

# Comment helpers

# do_comment_create(project_id, project, params, user_id, user_name,
# attach=None) makes a comment on an object of a project this user owns: the
# owner's own, and one another app's service event makes for the user.
# attach(comment_id), where given, saves the files that came with it. A
# member's comment arrives as comment/submit instead (event_comment_submit).
def do_comment_create(project_id, project, params, user_id, user_name, attach=None):
	object_id = params.get("object")
	content = params.get("content")
	parent = params.get("parent") or ""
	if type(content) != "string" or not content.strip():
		return {"error": "errors.content_is_required", "code": 400}
	if check_length(content, 50000):
		return {"error": "errors.content_too_long", "code": 400}
	if type(object_id) != "string" or not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		return {"error": "errors.object_not_found", "code": 404}
	if type(parent) != "string":
		return {"error": "errors.invalid_data", "code": 400}
	# Same binding the HTTP owner path applies: a parent on another object's
	# thread is stored, broadcast, and rendered nowhere.
	if parent and not mochi.db.exists("select 1 from comments where id=? and object=?", parent, object_id):
		return {"error": "errors.parent_comment_not_found", "code": 404}
	# Minted here and returned, never the caller's: a chosen id could name an
	# object's or another comment's row, and everything keyed on it.
	comment_id = mochi.uid()
	now = mochi.time.now()
	comment_merge({"id": comment_id, "object": object_id, "parent": parent, "author": user_id, "name": user_name, "content": content.strip(), "created": now, "edited": 0})
	attachments = attach(comment_id) if attach else []
	object_set(object_id, {"updated": now})
	log_activity(object_id, user_id, "commented")
	# Auto-watch commenter on owner's server
	row_merge("watchers", ["object", "user"], {"object": object_id, "user": user_id, "created": now})
	# Broadcast with attachment metadata
	comment_event = {
		"project": project_id, "object": object_id, "id": comment_id,
		"parent": parent, "author": user_id, "name": user_name,
		"content": content.strip(), "created": now, "user": user_id
	}
	if attachments:
		comment_event["attachments"] = attachments_meta(attachments, now)
	broadcast_event(project_id, "comment/create", comment_event)
	# Notify owner if watching
	owner_id = get_owner_identity(project_id)
	notify_watchers(object_id, project_id, owner_id, user_id, comment_body(user_name, content), "comment:" + comment_id)
	# A comment can name someone, whoever wrote it.
	notify_mentions(object_id, project_id, content, user_id, user_name, comment_id, mentions_input(params.get("mentions")))
	return {
		"id": comment_id, "parent": parent,
		"author": user_id, "name": user_name,
		"content": content.strip(), "created": now, "edited": 0,
		"children": [], "attachments": attachments,
	}

# do_comment_update(project_id, project, params, user_id, save=None): the
# author's edit of a comment on a project this server owns. params["remove"]
# names the comment's attachments it drops; save(comment_id), where given,
# saves the files the request brought onto the comment (a member's arrive
# pushed beforehand, event_attachment_push). The subscribers are told the
# attachments the comment holds now where the edit changed them.
def do_comment_update(project_id, project, params, user_id, save=None):
	object_id = params.get("object")
	comment_id = params.get("comment")
	content = params.get("content")
	if not object_id or not comment_id:
		return {"error": "errors.object_and_comment_id_required", "code": 400}
	# Same binding as above: the object must be in the routed project.
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		return {"error": "errors.object_not_found", "code": 404}

	comment = mochi.db.row("select * from comments where id=? and object=?", comment_id, object_id)
	if not comment:
		return {"error": "errors.comment_not_found", "code": 404}
	if comment["author"] != user_id:
		return {"error": "errors.cannot_edit_others_comment", "code": 403}
	if type(content) != "string" or not content.strip():
		return {"error": "errors.content_is_required", "code": 400}
	if check_length(content, 50000):
		return {"error": "errors.content_too_long", "code": 400}
	# A member's edit arrives forwarded, its list as the member's server sent it.
	removals = removals_input(params.get("remove"))
	if removals == None:
		return {"error": "errors.invalid_data", "code": 400}
	for id in removals:
		if not comment_attachment(comment_id, id):
			return {"error": "errors.attachment_not_found", "code": 404}
	added = save(comment_id) if save else []
	for id in removals:
		attachment_delete(id)  # attachment-ok: the author's own comment's attachments, bound to it above
	now = mochi.time.now()
	comment_set(comment_id, {"content": content.strip(), "edited": now})
	update = {
		"project": project_id, "object": object_id,
		"id": comment_id, "content": content.strip(), "edited": now, "user": user_id
	}
	# The attachments the comment holds now, a member's pushed files included,
	# which the subscribers' copies are brought to.
	attachments = attachment_list(comment_id, project_id, "comment") or []
	update["attachments"] = attachments_meta(attachments, now)
	if added or removals:
		object_set(object_id, {"updated": now})
	broadcast_event(project_id, "comment/update", update)
	return {"success": True, "attachments": attachments}

def do_comment_delete(project_id, project, params, user_id):
	object_id = params.get("object")
	comment_id = params.get("comment")
	if not object_id or not comment_id:
		return {"error": "errors.object_and_comment_id_required", "code": 400}
	# Same binding as above: the object must be in the routed project.
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		return {"error": "errors.object_not_found", "code": 404}

	comment = mochi.db.row("select * from comments where id=? and object=?", comment_id, object_id)
	if not comment:
		return {"error": "errors.comment_not_found", "code": 404}
	if comment["author"] != user_id:
		return {"error": "errors.cannot_delete_another_user_s_comment", "code": 403}
	delete_comment_tree(comment_id, project_id)
	broadcast_event(project_id, "comment/delete", {
		"project": project_id, "object": object_id, "id": comment_id, "user": user_id
	})
	return {"success": True}

# Object helpers
def do_object_create(project_id, project, params, user_id):
	obj_class = params.get("class")
	if not obj_class:
		return {"error": "errors.class_is_required", "code": 400}
	# A forwarded create's params are a member's JSON: a class or a parent
	# that is not text is refused before either is bound or judged, as
	# do_object_update and do_object_move refuse a parent.
	if type(obj_class) != "string":
		return {"error": "errors.invalid_class", "code": 400}
	parent = params.get("parent")
	if parent == None:
		parent = ""
	if type(parent) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	class_row = mochi.db.row("select id from classes where project=? and id=?", project_id, obj_class)
	if not class_row:
		return {"error": "errors.invalid_class", "code": 400}
	title = params.get("title") or ""
	if type(title) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	if check_length(title, 500):
		return {"error": "errors.title_too_long", "code": 400}
	submitted, problem = create_values(params.get("values"))
	if problem:
		return {"error": problem, "code": 400}

	kept, invalid = create_values_check(project_id, obj_class, submitted)
	if invalid:
		return {"error": invalid["key"], "args": invalid.get("args"), "code": 400}

	# The title is a value of the class's title field, so it meets that
	# field's type and constraints as any value written to it does.
	title_field_row = mochi.db.row("select title from classes where project=? and id=?", project_id, obj_class)
	title_field = title_field_row["title"] if title_field_row else ""
	if title and title_field:
		invalid = validate_field_value(project_id, obj_class, title_field, title)
		if invalid:
			return {"error": invalid["key"], "args": invalid.get("args"), "code": 400}
	object_id = mochi.uid()
	now = mochi.time.now()
	# The key and the number are read and the row written under one lock, so a
	# move or another create beside this one cannot mint the same key, and no
	# other create can take the same number. The number is the next after the
	# project's highest (the objects(project, number) index makes the max() a
	# seek), not a shared counter. The hierarchy is judged under the same lock,
	# on the parent's class as it stands, so a class change or a reparent of the
	# parent committing first cannot leave the object under a parent its class
	# may not have. Fault point "hold/create": the seconds a create waits
	# before it takes the lock, so a flow changes the parent meanwhile.
	development_hold("hold/create")
	handle = mochi.db.transaction()
	problem = hierarchy_check(project_id, obj_class, parent, handle)
	if problem:
		handle.rollback()
		return {"error": "errors.hierarchy_disallowed" if problem[1] == 400 else problem[0], "code": problem[1]}
	row_set("projects", "id=?", [project_id], {"updated": now}, handle)
	new_counter = handle.row("select coalesce(max(number), 0) + 1 as next from objects where project=?", project_id)["next"]
	initial_rank = rank_after_all(project_id, None, handle)
	# Its first version, with its values in the same transaction: the create is
	# the object's first change (version_take).
	row_merge("objects", ["id"], {"id": object_id, "project": project_id, "class": obj_class, "number": new_counter, "parent": parent, "rank": initial_rank, "created": now, "updated": now, "version": 1}, handle)
	values = {}
	for field, value in kept.items():
		value_merge(object_id, field, value, handle)
		values[field] = value
	if title and title_field:
		value_merge(object_id, title_field, title, handle)
		values[title_field] = title
	# Before the commit, as each later change of the object is (events_commit).
	events_commit(project_id, [{"event": "object/create", "data": {
		"project": project_id, "id": object_id, "class": obj_class,
		"number": new_counter, "parent": parent, "rank": initial_rank, "values": values,
		"created": now, "updated": now, "user": user_id, "version": 1,
	}}], handle)
	row_merge("watchers", ["object", "user"], {"object": object_id, "user": user_id, "created": now})
	# Auto-watch assigned users, as a value set does
	for f in mochi.db.rows("select id from fields where project=? and class=? and fieldtype='user'", project_id, obj_class) or []:
		if values.get(f["id"]):
			row_merge("watchers", ["object", "user"], {"object": object_id, "user": values[f["id"]], "created": now})
	# After the broadcast: a subscriber sent the activity first holds no object
	# for it yet, and pulls the whole schema again to find one.
	log_activity(object_id, user_id, "created")
	# Notify owner when subscriber creates an object
	owner_id = get_owner_identity(project_id)
	if owner_id and owner_id != user_id:
		obj = mochi.db.row("select number, class from objects where id=?", object_id)
		display = get_object_display(project, obj, object_id)
		notify("update/created", object_id, display, mochi.app.label("notifications.body.created"), object_url(project_id, object_id), "update/created:" + object_id, project["name"])
	# A member assigning the owner on create tells them, as a value set does.
	values_assigned(project_id, object_id, owner_id, user_id, values, "version:1")
	return {"id": object_id, "number": new_counter, "rank": initial_rank,
			"created": now, "updated": now, "version": 1,
			"readable": project["prefix"] + "-" + str(new_counter), "values": values}

def do_object_update(project_id, project, params, user_id):
	object_id = params.get("object")
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	row = mochi.db.row("select * from objects where id=? and project=?", object_id, project_id)
	if not row:
		return {"error": "errors.object_not_found", "code": 404}
	# Same as the HTTP twin: a bad class refuses the whole update.
	new_class = params.get("class")
	if new_class and new_class != row["class"] and not mochi.db.exists("select 1 from classes where project=? and id=?", project_id, new_class):
		return {"error": "errors.class_not_found", "code": 404}
	parent = params.get("parent")
	answer = object_update(project_id, row, parent, new_class, user_id)
	if answer.get("error"):
		return answer
	# Notify owner if watching
	owner_id = get_owner_identity(project_id)
	notify_watchers(object_id, project_id, owner_id, user_id, mochi.app.label("notifications.body.updated"), occurrence(answer.get("version")))
	# What it wrote, with its time, which the subscriber that forwarded it
	# stamps its copy with, as a move's answer carries.
	return answer

def do_object_delete(project_id, project, params, user_id):
	object_id = params.get("object")
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	if not row:
		return {"error": "errors.object_not_found", "code": 404}
	# Notify owner before cascade (watchers get deleted in cascade)
	owner_id = get_owner_identity(project_id)
	notify_watchers(object_id, project_id, owner_id, user_id, mochi.app.label("notifications.body.deleted"), "deleted")
	delete_object_cascade(project_id, object_id, user_id)
	return {"success": True}

def do_object_move(project_id, project, params, user_id):
	object_id = params.get("object")
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	row = mochi.db.row("select id, class, parent from objects where id=? and project=?", object_id, project_id)
	if not row:
		return {"error": "errors.object_not_found", "code": 404}
	field = params.get("field", "")
	if type(field) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	value = params.get("value")
	if value != None and type(value) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	clear = params.get("clear", "") == "true"
	# Same as the HTTP twin: every value is checked, under the move's lock,
	# before anything changes (object_move).
	row_field, row_value = row_input(params.get("row"))
	new_rank = params.get("rank")
	# Reachable over P2P from any subscriber with write access: int() on a
	# non-integer would abort the owner-side handler, so answer a clean 400.
	if new_rank != None and not mochi.text.valid(str(new_rank), "integer"):
		return {"error": "errors.invalid_value", "code": 400}
	if params.get("scope") != None and type(params.get("scope")) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	# The HTTP twin's parent and place among its children in one move.
	parent = params.get("parent")
	if parent != None and params.get("promote", "") == "true":
		return {"error": "errors.invalid_value", "code": 400}
	# The subscriber that asked for the move writes what the answer names, and
	# the owner is told when watching.
	answer = object_move(project_id, row, {
		"field": field, "value": value, "clear": clear, "lane": row_field, "row": row_value,
		"parent": parent, "promote": params.get("promote", "") == "true", "scope": params.get("scope"),
		"after": params.get("after"), "before": params.get("before"), "rank": new_rank,
	}, user_id, True)
	# Core decodes at most 10,000 elements in one array of a stream, so the
	# answer carries the moved object's key first and at most RANK_CHUNK in
	# all; the broadcasts, in chunks, bring the rest of a large spread, and the
	# clients reload on the object/ranks each lands as.
	if answer.get("ranks"):
		answer["ranks"] = ([r for r in answer["ranks"] if r["id"] == object_id] + [r for r in answer["ranks"] if r["id"] != object_id])[:development("ranks/chunk", RANK_CHUNK)]
	return answer

# Validate a YYYY-MM-DD calendar date.
def is_iso_date(value):
	parts = value.split("-")
	if len(parts) != 3:
		return False
	if len(parts[0]) != 4 or len(parts[1]) != 2 or len(parts[2]) != 2:
		return False
	for p in parts:
		if not mochi.text.valid(p, "natural"):
			return False
	month = int(parts[1])
	day = int(parts[2])
	return month >= 1 and month <= 12 and day >= 1 and day <= 31

# value_refused(project_id, object_id, field, value) -> whether a value a peer sent
# for a field of an object cannot be one. A user field holds an entity id or
# nothing: clients build the person's avatar address from it, and fetch it with
# the session, so a path there would name another action. Within a transaction
# (handle) the read goes through it.
def value_refused(project_id, object_id, field, value, handle=None):
	if value == None or str(value) == "":
		return False
	row = (handle or mochi.db).row("select f.fieldtype as fieldtype from objects o join fields f on f.project=o.project and f.class=o.class and f.id=? where o.id=? and o.project=?", field, object_id, project_id)
	return row != None and row["fieldtype"] == "user" and not mochi.text.valid(str(value), "entity")

# value_write(project_id, object_id, field, value, handle=None, guard=None) ->
# whether it wrote one value the owner sent to a replica's copy of an object.
# Every path that writes the owner's values - the events, the schema's parts,
# the sync batch and the answers to forwarded changes - goes through it, so no
# choice of path skips a check: the field is a non-empty string, the value a
# string, and a user field takes only an entity id (value_refused). Within a
# transaction (handle) the read and the write go through it; guard is
# row_merge's.
def value_write(project_id, object_id, field, value, handle=None, guard=None):
	if type(field) != "string" or not field or type(value) != "string":
		return False
	if value_refused(project_id, object_id, field, value, handle):
		return False
	return row_merge("values", ["object", "field"], {"object": object_id, "field": field, "value": value}, handle, guard)

# First violation of a field's type and constraints as {"key", "args"}, or None.
# Empty values always pass ("required" is checked elsewhere); the regex
# `pattern` constraint is not enforced - Starlark has no regex API. Reads go
# through handle, within a transaction.
def validate_field_value(project_id, class_id, field_id, value, handle=None):
	database = handle or mochi.db
	value = "" if value == None else str(value)
	if value == "":
		return None
	field = database.row("select fieldtype, min, max, minlength, maxlength from fields where project=? and class=? and id=?", project_id, class_id, field_id)
	if not field:
		return None
	ftype = field["fieldtype"]

	if ftype == "enumerated":
		if not database.exists("select 1 from options where project=? and class=? and field=? and id=?", project_id, class_id, field_id, value):
			return {"key": "errors.invalid_option"}

	elif ftype == "number":
		if not numeral(value):
			return {"key": "errors.value_not_a_number"}
		number = float(value)
		if numeral(field["min"]) and number < float(field["min"]):
			return {"key": "errors.value_below_minimum", "args": {"minimum": field["min"]}}
		if numeral(field["max"]) and number > float(field["max"]):
			return {"key": "errors.value_above_maximum", "args": {"maximum": field["max"]}}

	elif ftype == "date":
		if not is_iso_date(value):
			return {"key": "errors.invalid_date"}
		# ISO dates compare correctly as strings.
		if field["min"] != "" and value < field["min"]:
			return {"key": "errors.value_below_minimum", "args": {"minimum": field["min"]}}
		if field["max"] != "" and value > field["max"]:
			return {"key": "errors.value_above_maximum", "args": {"maximum": field["max"]}}

	elif ftype == "text":
		# A text field's lengths are stated to users in characters.
		length = text_length(value)
		if field["minlength"] and length < field["minlength"]:
			return {"key": "errors.minimum_length", "args": {"minimum": field["minlength"]}}
		if field["maxlength"] and length > field["maxlength"]:
			return {"key": "errors.maximum_length", "args": {"maximum": field["maxlength"]}}

	elif ftype == "checkbox":
		if value not in ("0", "1", "true", "false"):
			return {"key": "errors.invalid_value"}

	elif ftype == "user":
		if not mochi.text.valid(value, "entity"):
			return {"key": "errors.invalid_value"}

	elif ftype == "checklist":
		if not checklist_valid(value):
			return {"key": "errors.invalid_value"}

	return None

# numeral(value) -> whether value is a decimal number float() takes: the numeric
# form with at most 300 digits before the point. float() raises on one past the
# largest double, about 309 digits, which would end the handler.
def numeral(value):
	if type(value) != "string" or not mochi.text.valid(value, "numeric"):
		return False
	return len(value.lstrip("-").split(".")[0]) <= 300

# Whether value is a checklist as clients write one: a JSON list of objects,
# each with a non-empty string id, a string text and a bool done. Lists stored
# before this check are repaired by the clients on read.
def checklist_valid(value):
	items = json.decode(value, None)
	if type(items) != "list":
		return False
	for item in items:
		if type(item) != "dict":
			return False
		if type(item.get("id")) != "string" or not item["id"]:
			return False
		if type(item.get("text")) != "string" or type(item.get("done")) != "bool":
			return False
	return True

# create_values(raw) -> (values, error key): the field values an object create
# carries, a JSON object of field id to string or its JSON text. None or "" is
# no values.
def create_values(raw):
	if raw == None or raw == "":
		return {}, None
	if type(raw) == "string":
		raw = json.decode(raw, None)
	if type(raw) != "dict":
		return None, "errors.invalid_value"
	for field, value in raw.items():
		if type(field) != "string" or type(value) != "string":
			return None, "errors.invalid_value"
	return raw, None

# create_values_check(project_id, class_id, values) -> (kept, problem): the
# values of a new object that name a field of its class and are not empty, or
# the first that cannot be stored as {"key", "args"}. Runs before the object
# row is written, so a refusal creates nothing.
def create_values_check(project_id, class_id, values):
	for value in values.values():
		if check_length(value, 50000):
			return None, {"key": "errors.value_too_long"}
	fields = {}
	for f in mochi.db.rows("select id from fields where project=? and class=?", project_id, class_id) or []:
		fields[f["id"]] = True
	kept = {}
	for field, value in values.items():
		if field not in fields or value == "":
			continue
		invalid = validate_field_value(project_id, class_id, field, value)
		if invalid:
			return None, invalid
		kept[field] = value
	return kept, None

# move_check(project_id, class_id, field, value, row_field, row_value, clear) ->
# the first value a move may not write as {"key", "args"}, or None. A value is
# the column of field the object moves into, which an empty one keeps and
# clear empties, and a row value its lane of row_field, which an empty one
# clears. Runs before the move changes anything, so a refused move changes
# nothing, under the move's lock, its reads through handle.
def move_check(project_id, class_id, field, value, row_field, row_value, clear, handle):
	for name in (field, row_field):
		if check_length(name, STRUCTURAL_LENGTH):
			return {"key": "errors.field_name_too_long"}
		if name and not handle.exists("select 1 from fields where project=? and class=? and id=?", project_id, class_id, name):
			return {"key": "errors.field_not_found"}
	# A value with no field would land under the empty field name and cascade
	# there. An empty value means "keep the current one", and a reorder within a
	# parent sends exactly that with no field. A clear empties the field, so it
	# names one and no value to write.
	if (value or clear) and not field:
		return {"key": "errors.field_not_found"}
	if clear and value:
		return {"key": "errors.invalid_value"}
	for name, written in ((field, value), (row_field, row_value)):
		if not written:
			continue
		if check_length(written, 50000):
			return {"key": "errors.value_too_long"}
		invalid = validate_field_value(project_id, class_id, name, written, handle)
		if invalid:
			return invalid
	return None

# Value helpers
def do_value_set(project_id, project, params, user_id):
	object_id = params.get("object")
	field_id = params.get("field")
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	if not field_id:
		return {"error": "errors.field_id_required", "code": 400}
	row = mochi.db.row("select id, class from objects where id=? and project=?", object_id, project_id)
	if not row:
		return {"error": "errors.object_not_found", "code": 404}
	field_row = mochi.db.row("select id, fieldtype from fields where project=? and class=? and id=?", project_id, row["class"], field_id)
	if not field_row:
		return {"error": "errors.invalid_field_for_this_class", "code": 400}
	new_value = params.get("value") or ""
	if type(new_value) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	if check_length(new_value, 50000):
		return {"error": "errors.value_too_long", "code": 400}
	invalid = validate_field_value(project_id, row["class"], field_id, new_value)
	if invalid:
		return {"error": invalid["key"], "args": invalid.get("args"), "code": 400}
	written, version, now = values_write(project_id, object_id, {field_id: str(new_value)}, user_id)
	values_notify(project_id, object_id, user_id, written, version)
	values_watch(object_id, written, {field_id: field_row["fieldtype"]}, now)
	# What it wrote, with its time and the object's version, which the
	# subscriber that forwarded it writes (values_answer).
	answer = {"success": True, "values": written, "updated": now}
	if version != None:
		answer["version"] = version
	return answer

# Link helpers
def do_link_create(project_id, project, params, user_id):
	object_id = params.get("object")
	target_id = params.get("target")
	linktype = params.get("linktype")
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	if not target_id:
		return {"error": "errors.target_object_is_required", "code": 400}
	if not linktype:
		return {"error": "errors.link_type_is_required", "code": 400}
	if linktype not in ["blocks", "relates", "duplicates"]:
		return {"error": "errors.invalid_link_type", "code": 400}
	source_row = mochi.db.row("select id from objects where id=? and project=?", object_id, project_id)
	target_row = mochi.db.row("select id from objects where id=? and project=?", target_id, project_id)
	if not source_row or not target_row:
		return {"error": "errors.object_not_found", "code": 404}
	if object_id == target_id:
		return {"error": "errors.cannot_link_object_to_itself", "code": 400}
	existing = mochi.db.exists("select 1 from links where source=? and target=? and linktype=?", object_id, target_id, linktype)
	if existing:
		return {"error": "errors.link_already_exists", "code": 400}
	now = mochi.time.now()
	row_merge("links", ["source", "target", "linktype"], {"project": project_id, "source": object_id, "target": target_id, "linktype": linktype, "created": now})
	log_activity(object_id, user_id, "linked", linktype, "", target_id)
	broadcast_event(project_id, "link/create", {
		"project": project_id, "source": object_id,
		"target": target_id, "linktype": linktype, "created": now, "user": user_id
	})
	# Notify owner if watching
	owner_id = get_owner_identity(project_id)
	notify_watchers(object_id, project_id, owner_id, user_id, mochi.app.label("notifications.body.link_added"), link_change("link", target_id, linktype, now))
	return {"success": True}

def do_link_delete(project_id, project, params, user_id):
	object_id = params.get("object")
	target_id = params.get("target")
	linktype = params.get("linktype")
	if not object_id or not target_id or not linktype:
		return {"error": "errors.object_target_and_linktype_are_required", "code": 400}
	if linktype not in ["blocks", "relates", "duplicates"]:
		return {"error": "errors.invalid_link_type", "code": 400}
	# The link removed, read first: its time names the removal, and a repeat of
	# the request, which finds none, tells the owner of nothing.
	link = mochi.db.row("select created from links where project=? and source=? and target=? and linktype=?", project_id, object_id, target_id, linktype)
	row_remove("links", "project=? and source=? and target=? and linktype=?", [project_id, object_id, target_id, linktype])
	broadcast_event(project_id, "link/delete", {
		"project": project_id, "source": object_id,
		"target": target_id, "linktype": linktype, "user": user_id
	})
	# Notify owner if watching
	if link:
		owner_id = get_owner_identity(project_id)
		notify_watchers(object_id, project_id, owner_id, user_id, mochi.app.label("notifications.body.link_removed"), link_change("unlink", target_id, linktype, link["created"]))
	return {"success": True}

# Attachment helper

# do_attachment_delete deletes an attachment of an item, or of a comment on it,
# for the owner's own action and a member's forwarded one. The attachment must
# sit in the project (attachment_in_project) and belong to the item the route
# names: the item's own, or a comment's on that item. A comment's attachment
# follows the comment's rule: its author, or the project's owner, may remove
# it, as only they may change the comment.
def do_attachment_delete(project_id, project, params, user_id):
	attachment_id = params.get("attachment")
	object_id = params.get("object")
	if not attachment_id:
		return {"error": "errors.attachment_id_required", "code": 400}
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		return {"error": "errors.object_not_found", "code": 404}
	if not attachment_identifier(attachment_id) or not attachment_exists(attachment_id):
		return {"error": "errors.attachment_not_found", "code": 404}
	# Unconditional: an object the caller does hold says nothing about the
	# attachment they named, so naming one must not stand in for binding the
	# attachment itself.
	if not attachment_in_project(attachment_id, project_id):
		return {"error": "errors.attachment_not_found", "code": 404}
	attachment = attachment_row(attachment_id)
	if attachment.get("kind") == "comment":
		comment = mochi.db.row("select object, author from comments where id=?", attachment["object"])
		if not comment or comment["object"] != object_id:
			return {"error": "errors.attachment_not_found", "code": 404}
		if user_id != comment["author"] and user_id != get_owner_identity(project_id):
			return {"error": "errors.access_denied", "code": 403}
	elif attachment["object"] != object_id:
		return {"error": "errors.attachment_not_found", "code": 404}
	attachment_delete(attachment_id)  # attachment-ok: callers check write access first; the attachment is bound to the object above, a comment's to its author or the owner
	broadcast_event(project_id, "attachment/remove", {
		"project": project_id, "attachment": attachment_id
	})
	return {"success": True}

# Copies attachments onto an object, each bound to this project before its
# bytes are touched, with its caption and description. The copies fan out as
# an upload's do.
def do_attachment_copy(project_id, project, params, user_id):
	object_id = params.get("object")
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	if not mochi.db.exists("select 1 from objects where id=? and project=?", object_id, project_id):
		return {"error": "errors.object_not_found", "code": 404}
	ids = params.get("attachments")
	if type(ids) not in ("list", "tuple") or not ids:
		return {"error": "errors.attachment_id_required", "code": 400}
	if len(ids) > attachment_store_maximum:
		return {"error": "errors.invalid_data", "code": 400}
	for id in ids:
		if not attachment_identifier(id) or not attachment_in_project(id, project_id):
			return {"error": "errors.attachment_not_found", "code": 404}
	copied = []
	for id in ids:
		source = attachment_row(id)
		att = attachment_copy(id, object_id, user_id, source.get("caption", ""), source.get("description", ""))
		if att:
			copied.append(att)
	if not copied:
		return {"attachments": []}
	now = mochi.time.now()
	object_set(object_id, {"updated": now})
	for att in copied:
		log_activity(object_id, user_id, "attached", "", "", att["name"])
	broadcast_event(project_id, "attachment/add", {
		"project": project_id, "object": object_id,
		"attachments": [{"id": att["id"], "name": att["name"], "size": att["size"], "content_type": att.get("type", ""), "rank": att.get("rank", 0), "created": att.get("created", now)} for att in copied]
	})
	return {"attachments": copied}

# Request helpers
def do_request_create(project_id, project, params, user_id):
	object_id = params.get("object")
	if not object_id:
		return {"error": "errors.object_id_required", "code": 400}
	obj = mochi.db.row("select * from objects where id=? and project=?", object_id, project_id)
	if not obj:
		return {"error": "errors.object_not_found", "code": 404}
	if check_length(params.get("title"), 500):
		return {"error": "errors.title_too_long", "code": 400}
	if check_length(params.get("description"), 50000):
		return {"error": "errors.description_too_long", "code": 400}
	if check_length(params.get("repository"), 500):
		return {"error": "errors.value_too_long", "code": 400}
	if check_length(params.get("source"), 500):
		return {"error": "errors.value_too_long", "code": 400}
	if check_length(params.get("target"), 500):
		return {"error": "errors.value_too_long", "code": 400}
	for key in ["type", "repository", "source", "target", "title", "description"]:
		if params.get(key) != None and type(params[key]) != "string":
			return {"error": "errors.invalid_value", "code": 400}
	request_type = params.get("type") or "merge"
	cls = mochi.db.row("select requests from classes where project=? and id=?", project_id, obj["class"])
	if not cls or request_type not in cls["requests"].split(","):
		return {"error": "errors.request_type_not_enabled_for_class", "args": {"type": request_type}, "code": 400}
	repository = params.get("repository") or ""
	source = params.get("source") or ""
	target = params.get("target") or ""
	title = params.get("title") or ""
	description = params.get("description") or ""
	draft = 1 if params.get("draft") == "1" else 0
	name = request_name(params.get("name")) if repository else ""
	now = mochi.time.now()
	request_id = mochi.uid()
	row_merge("requests", ["id"], {"id": request_id, "object": object_id, "type": request_type, "repository": repository, "source": source, "target": target, "status": "open", "title": title, "description": description, "draft": draft, "created": now, "updated": now, "name": name})
	request_data = {
		"id": request_id, "object": object_id, "type": request_type,
		"repository": repository, "source": source, "target": target,
		"status": "open", "title": title, "description": description,
		"draft": draft, "created": now, "updated": now, "name": name,
	}
	broadcast_event(project_id, "request/create", {"project": project_id, "request": request_data})
	return request_data

def do_request_update(project_id, project, params, user_id):
	request_id = params.get("request")
	if not request_id:
		return {"error": "errors.request_id_required", "code": 400}
	req = mochi.db.row("select r.* from requests r join objects o on r.object=o.id where r.id=? and o.project=?", request_id, project_id)
	if not req:
		return {"error": "errors.request_not_found", "code": 404}
	if check_length(params.get("title"), 500):
		return {"error": "errors.title_too_long", "code": 400}
	if check_length(params.get("description"), 50000):
		return {"error": "errors.description_too_long", "code": 400}
	if check_length(params.get("repository"), 500):
		return {"error": "errors.value_too_long", "code": 400}
	if check_length(params.get("source"), 500):
		return {"error": "errors.value_too_long", "code": 400}
	if check_length(params.get("target"), 500):
		return {"error": "errors.value_too_long", "code": 400}
	status = params.get("status")
	if status and status not in REQUEST_SETTABLE:
		return {"error": "errors.invalid_status", "code": 400}
	# Every input is judged above, and the change is one write. The repository,
	# branches and description are set as given, "" clearing them; an empty
	# status, title or draft leaves the request's own. A new repository takes
	# the name the caller's server knows it by, or none.
	updates = {}
	for key in ["repository", "source", "target", "description"]:
		value = params.get(key)
		if value != None:
			if type(value) != "string":
				return {"error": "errors.invalid_value", "code": 400}
			updates[key] = value
	if "repository" in updates:
		updates["name"] = request_name(params.get("name")) if updates["repository"] else ""
	for key in ["status", "title"]:
		value = params.get(key)
		if value:
			if type(value) != "string":
				return {"error": "errors.invalid_value", "code": 400}
			updates[key] = value
	if params.get("draft"):
		updates["draft"] = 1 if params["draft"] == "1" else 0
	if updates:
		updates["updated"] = mochi.time.now()
		row_set("requests", "id=?", [request_id], updates)
	req = mochi.db.row("select " + ", ".join(["r." + column for column in REQUEST_COLUMNS.split(", ")]) + " from requests r join objects o on r.object=o.id where r.id=? and o.project=?", request_id, project_id)
	broadcast_event(project_id, "request/update", {"project": project_id, "request": req})
	return req

def do_request_delete(project_id, project, params, user_id):
	request_id = params.get("request")
	if not request_id:
		return {"error": "errors.request_id_required", "code": 400}
	req = mochi.db.row("select r.* from requests r join objects o on r.object=o.id where r.id=? and o.project=?", request_id, project_id)
	if not req:
		return {"error": "errors.request_not_found", "code": 404}
	row_remove("requests", "id=?", [request_id])
	broadcast_event(project_id, "request/delete", {
		"project": project_id, "id": request_id, "object": req["object"]
	})
	return {"success": True}

# do_request_merged records a request of this project merged, for a member
# whose server merged its branches (action_repositories_merge): the owner
# holds the request, and tells its members. The repository, source and target
# merged must be the request's own, so a merge of other branches marks no
# request merged; one already merged, its answer lost, is answered as recorded.
def do_request_merged(project_id, project, params, user_id):
	request_id = params.get("request")
	if not request_id:
		return {"error": "errors.request_id_required", "code": 400}
	req = mochi.db.row("select r.status, r.repository, r.source, r.target from requests r join objects o on r.object=o.id where r.id=? and o.project=?", request_id, project_id)
	if not req:
		return {"error": "errors.request_not_found", "code": 404}
	if not request_names(req, params.get("repository"), params.get("source"), params.get("target")):
		return {"error": "errors.request_changed", "code": 409}
	if req["status"] != "merged":
		request_merged(project_id, request_id)
	return {"success": True}

# request_name(value) -> the repository name a request is given: text of at
# most 255 characters that a name may hold, else none. It comes from the
# server of whoever chose the repository, which may be a member's.
def request_name(value):
	if type(value) != "string" or not value or check_length(value, 255) or not mochi.text.valid(value, "display"):
		return ""
	return value

# repository_name(repository) -> the name of a repository of this user's, as
# the repositories service lists them, or "" for one it does not list.
def repository_name(repository):
	if not repository:
		return ""
	for row in mochi.service.call("repositories", "list") or []:
		if type(row) == "dict" and row.get("id") == repository:
			return request_name(row.get("name"))
	return ""

# Class helpers
def do_class_create(project_id, project, params):
	name = params.get("name")
	if type(name) != "string" or not name.strip():
		return {"error": "errors.name_is_required", "code": 400}
	if check_length(name, 100):
		return {"error": "errors.name_too_long", "code": 400}
	requests, refusal = class_requests(params.get("requests") or "")
	if refusal:
		return refusal
	class_id = structural_id(name)
	if not class_id:
		return {"error": "errors.invalid_name", "code": 400}
	if name_held(mochi.db.rows("select name from classes where project=?", project_id), name):
		return {"error": "errors.class_name_taken", "code": 400}
	class_id = structural_unique(class_id, lambda id: mochi.db.exists("select 1 from classes where project=? and id=?", project_id, id))
	if not class_id:
		return {"error": "errors.class_name_taken", "code": 400}
	max_rank = mochi.db.row("select max(rank) as m from classes where project=?", project_id)
	rank = (max_rank["m"] or 0) + 1 if max_rank else 0
	row_merge("classes", ["project", "id"], {"project": project_id, "id": class_id, "name": name.strip(), "rank": rank, "requests": requests, "title": "title"})
	row_merge("fields", ["project", "class", "id"], {"project": project_id, "class": class_id, "id": "title", "name": mochi.app.label("field.title"), "fieldtype": "text", "flags": "required,sort", "rank": 0})
	row_merge("hierarchy", ["project", "class", "parent"], {"project": project_id, "class": class_id, "parent": ""})
	broadcast_event(project_id, "class/create", {
		"project": project_id, "id": class_id, "name": name.strip(), "rank": rank, "requests": requests, "title": "title"
	})
	return {"id": class_id, "name": name.strip(), "rank": rank}

# class_requests(value) -> (requests, refusal): the request types a class/create
# or class/update names for a class, comma-separated, "none" for none.
def class_requests(value):
	if type(value) != "string":
		return None, {"error": "errors.invalid_value", "code": 400}
	if len(value) > 200:
		return None, {"error": "errors.value_too_long", "code": 400}
	return "" if value == "none" else value, None

# do_class_update changes a class's name, request types and title field, for the
# owner's own action and a subscriber's forwarded one. Every input is judged
# before the one write: an empty name or request list leaves the class's own, a
# title of "" unsets it, and any other title is a field of the class.
def do_class_update(project_id, project, params):
	class_id = params.get("class")
	if not class_id:
		return {"error": "errors.type_id_required", "code": 400}
	class_row = mochi.db.row("select * from classes where project=? and id=?", project_id, class_id)
	if not class_row:
		return {"error": "errors.class_not_found", "code": 404}
	updates = {}
	name = params.get("name")
	if name:
		if type(name) != "string" or not name.strip():
			return {"error": "errors.name_is_required", "code": 400}
		if check_length(name, 100):
			return {"error": "errors.name_too_long", "code": 400}
		updates["name"] = name.strip()
	if params.get("requests"):
		requests, refusal = class_requests(params["requests"])
		if refusal:
			return refusal
		updates["requests"] = requests
	title = params.get("title")
	if title != None:
		if type(title) != "string":
			return {"error": "errors.field_not_found", "code": 400}
		if check_length(title, STRUCTURAL_LENGTH):
			return {"error": "errors.title_too_long", "code": 400}
		if title and not mochi.db.exists("select 1 from fields where project=? and class=? and id=?", project_id, class_id, title):
			return {"error": "errors.field_not_found", "code": 400}
		updates["title"] = title
	if updates:
		row_set("classes", "project=? and id=?", [project_id, class_id], updates)
	broadcast_event(project_id, "class/update", {
		"project": project_id, "id": class_id, "name": updates.get("name", class_row["name"]),
		"requests": updates.get("requests", class_row["requests"]),
		"title": updates.get("title", class_row["title"])
	})
	return {"success": True}

def do_class_delete(project_id, project, params):
	class_id = params.get("class")
	if not class_id:
		return {"error": "errors.class_id_required", "code": 400}
	has_objects = mochi.db.exists("select 1 from objects where project=? and class=?", project_id, class_id)
	if has_objects:
		return {"error": "errors.class_in_use", "code": 400}
	# view_classes has a foreign key to classes(project, id); delete its rows
	# before the class row or the delete fails with "FOREIGN KEY constraint
	# failed". Also clear hierarchy rows where this class is a parent.
	row_remove("options", "project=? and class=?", [project_id, class_id])
	row_remove("fields", "project=? and class=?", [project_id, class_id])
	row_remove("view_classes", "project=? and class=?", [project_id, class_id])
	row_remove("hierarchy", "project=? and class=?", [project_id, class_id])
	row_remove("hierarchy", "project=? and parent=?", [project_id, class_id])
	row_remove("classes", "project=? and id=?", [project_id, class_id])
	broadcast_event(project_id, "class/delete", {"project": project_id, "id": class_id})
	return {"success": True}

# Field helpers
def do_field_create(project_id, project, params):
	class_id = params.get("class")
	if not class_id:
		return {"error": "errors.type_id_required", "code": 400}
	class_row = mochi.db.row("select id from classes where project=? and id=?", project_id, class_id)
	if not class_row:
		return {"error": "errors.type_not_found", "code": 404}
	name = params.get("name")
	if type(name) != "string" or not name.strip():
		return {"error": "errors.name_is_required", "code": 400}
	if check_length(name, 100):
		return {"error": "errors.name_too_long", "code": 400}
	if type(params.get("flags") or "") != "string":
		return {"error": "errors.invalid_value", "code": 400}
	if check_length(params.get("flags"), 200):
		return {"error": "errors.value_too_long", "code": 400}
	fieldtype = params.get("fieldtype") or "text"
	if fieldtype not in FIELD_TYPES:
		return {"error": "errors.invalid_field_type", "code": 400}
	field_id = structural_id(name)
	if not field_id:
		return {"error": "errors.invalid_name", "code": 400}
	if name_held(mochi.db.rows("select name from fields where project=? and class=?", project_id, class_id), name):
		return {"error": "errors.a_field_with_this_name_already_exists", "code": 400}
	field_id = structural_unique(field_id, lambda id: mochi.db.exists("select 1 from fields where project=? and class=? and id=?", project_id, class_id, id))
	if not field_id:
		return {"error": "errors.a_field_with_this_name_already_exists", "code": 400}
	max_rank = mochi.db.row("select max(rank) as m from fields where project=? and class=?", project_id, class_id)
	rank = (max_rank["m"] or 0) + 1 if max_rank else 0
	flags = params.get("flags") or ""
	multi = 1 if params.get("multi") == "1" or params.get("multi") == "true" else 0
	card = 1 if params.get("card") != "0" and params.get("card") != "false" else 0
	rows = safe_int(params.get("rows"), 1)
	row_merge("fields", ["project", "class", "id"], {"project": project_id, "class": class_id, "id": field_id, "name": name.strip(), "fieldtype": fieldtype, "flags": flags, "multi": multi, "rank": rank, "card": card, "rows": rows})
	broadcast_event(project_id, "field/create", {
		"project": project_id, "class": class_id, "id": field_id,
		"name": name.strip(), "fieldtype": fieldtype, "flags": flags,
		"multi": multi, "rank": rank, "card": card, "rows": rows
	})
	return {"id": field_id, "name": name.strip(), "fieldtype": fieldtype, "rank": rank}

# The columns of a view that each name one field.
VIEW_FIELD_COLUMNS = ["columns", "rows", "sort", "border"]

# field_rename(project_id, class_id, old_id, new_id, handle) gives a field of a
# class a new id, within the caller's transaction: a row under the new id
# copying the old one's columns, then its options, the values of the class's
# objects, their activity and the class's title pointer moved to it, then the
# old row deleted. Options reference their field (a foreign key with no update
# action), so the new row exists before they move and the old one goes after.
# A view names a field by id for every class it shows, so only a view in which
# no other class keeps a field of the old id follows the rename (view_shares):
# rewriting one that does would take that class's field from it.
def field_rename(project_id, class_id, old_id, new_id, handle):
	columns = ", ".join(["\"" + c + "\"" for c in FIELD_COLUMNS if c not in ["class", "id"]])
	handle.execute("insert into fields (project, class, id, " + columns + ") select project, class, ?, " + columns + " from fields where project=? and class=? and id=?", new_id, project_id, class_id, old_id)
	handle.execute("update options set field=? where project=? and class=? and field=?", new_id, project_id, class_id, old_id)
	# A value the class's objects hold under the new id belongs to no field
	# (the class has none of that id), so it gives way to the moving one.
	handle.execute("delete from \"values\" where field=? and object in (select id from objects where project=? and class=?)", new_id, project_id, class_id)
	handle.execute("update \"values\" set field=? where field=? and object in (select id from objects where project=? and class=?)", new_id, old_id, project_id, class_id)
	handle.execute("update activity set field=? where field=? and object in (select id from objects where project=? and class=?)", new_id, old_id, project_id, class_id)
	for view in views_for_class(project_id, class_id, handle):
		if view_shares(project_id, view, class_id, old_id, handle):
			continue
		# view_fields is keyed (project, view, field): a view already listing the
		# new id keeps that row, with the place the user gave it.
		if handle.exists("select 1 from view_fields where project=? and view=? and field=?", project_id, view, new_id):
			handle.execute("delete from view_fields where project=? and view=? and field=?", project_id, view, old_id)
		else:
			handle.execute("update view_fields set field=? where project=? and view=? and field=?", new_id, project_id, view, old_id)
		for column in VIEW_FIELD_COLUMNS:
			handle.execute("update views set \"" + column + "\"=? where project=? and id=? and \"" + column + "\"=?", new_id, project_id, view, old_id)
	handle.execute("update classes set title=? where project=? and id=? and title=?", new_id, project_id, class_id, old_id)
	handle.execute("delete from fields where project=? and class=? and id=?", project_id, class_id, old_id)

# field_remove(project_id, class_id, field_id, handle) deletes a field of a class
# and every reference to it, within the caller's transaction: the values of the
# class's objects, its options, the class's title pointer, which becomes unset,
# and the field's place in every view showing the class that no other class it
# shows keeps a field of that id for (view_shares). Activity keeps the id: it is
# history.
def field_remove(project_id, class_id, field_id, handle):
	handle.execute("delete from \"values\" where field=? and object in (select id from objects where project=? and class=?)", field_id, project_id, class_id)
	for view in views_for_class(project_id, class_id, handle):
		if view_shares(project_id, view, class_id, field_id, handle):
			continue
		handle.execute("delete from view_fields where project=? and view=? and field=?", project_id, view, field_id)
		for column in VIEW_FIELD_COLUMNS:
			handle.execute("update views set \"" + column + "\"='' where project=? and id=? and \"" + column + "\"=?", project_id, view, field_id)
	handle.execute("update classes set title='' where project=? and id=? and title=?", project_id, class_id, field_id)
	handle.execute("delete from options where project=? and class=? and field=?", project_id, class_id, field_id)
	handle.execute("delete from fields where project=? and class=? and id=?", project_id, class_id, field_id)

# views_for_class(project_id, class_id, handle) -> the ids of the views that show
# a class: those naming it in view_classes, and those naming no class, which
# show every class.
def views_for_class(project_id, class_id, handle):
	rows = handle.rows("select id from views where project=? and (id in (select view from view_classes where project=? and class=?) or id not in (select view from view_classes where project=?))", project_id, project_id, class_id, project_id) or []
	return [row["id"] for row in rows]

# view_shares(project_id, view_id, class_id, field_id, handle) -> whether a class
# the view shows, other than class_id, has a field field_id: every class when
# the view names none.
def view_shares(project_id, view_id, class_id, field_id, handle):
	return handle.exists("select 1 from fields where project=? and id=? and class!=? and (class in (select class from view_classes where project=? and view=?) or not exists (select 1 from view_classes where project=? and view=?))", project_id, field_id, class_id, project_id, view_id, project_id, view_id)

# Every field attribute a field/update takes. The subscriber's forward and
# do_field_update both read this list, so a new attribute cannot reach one path
# and not the other.
FIELD_ATTRIBUTES = ["name", "flags", "multi", "card", "position", "rows", "id",
	"min", "max", "pattern", "minlength", "maxlength", "prefix", "suffix", "format"]

# field_updates(params) -> (updates, refusal): the columns a field/update writes,
# each attribute it names judged as its column's value, with the refusal for
# the first that is not one, so nothing is written for a request any part of
# which is refused. The params come from the owner's own client and, forwarded,
# from a subscriber's, so each is checked for its type before it is used: a
# method called on the wrong type ends the handler. A text attribute is at most
# 1000 characters, as a replica takes it (field_row); rows is a whole number,
# with "" restoring the single line.
def field_updates(params):
	updates = {}
	name = params.get("name")
	if name != None:
		if type(name) != "string" or not name.strip():
			return None, {"error": "errors.name_is_required", "code": 400}
		if check_length(name, 100):
			return None, {"error": "errors.name_too_long", "code": 400}
		updates["name"] = name.strip()
	flags = params.get("flags")
	if flags != None:
		if type(flags) != "string":
			return None, {"error": "errors.invalid_value", "code": 400}
		if check_length(flags, 200):
			return None, {"error": "errors.value_too_long", "code": 400}
		updates["flags"] = flags
	for key in ["multi", "card"]:
		value = params.get(key)
		if value != None:
			updates[key] = 1 if value in ("1", "true") else 0
	for key in ["min", "max", "pattern", "prefix", "suffix", "format", "position"]:
		value = params.get(key)
		if value != None:
			if type(value) != "string":
				return None, {"error": "errors.invalid_value", "code": 400}
			if check_length(value, 1000):
				return None, {"error": "errors.value_too_long", "code": 400}
			updates[key] = value
	for key in ["minlength", "maxlength"]:
		value = params.get(key)
		if value != None:
			updates[key] = safe_int(value)
	rows = params.get("rows")
	if rows != None:
		if rows == "":
			updates["rows"] = 1
		elif type(rows) == "string" and len(rows) <= 9 and mochi.text.valid(rows, "integer") and int(rows) >= 0:
			updates["rows"] = int(rows)
		elif type(rows) == "int" and rows >= 0 and rows < 1000000000:
			updates["rows"] = rows
		else:
			return None, {"error": "errors.invalid_value", "code": 400}
	return updates, None

# field_identifier(field_id, value) -> (new_id, refusal): the id a field/update
# renames field_id to, None when it names none or the one it has.
def field_identifier(field_id, value):
	if value == None:
		return None, None
	if type(value) != "string":
		return None, {"error": "errors.invalid_field_id", "code": 400}
	new_id = value.strip().lower()
	if not new_id:
		return None, {"error": "errors.field_id_cannot_be_empty", "code": 400}
	if text_length(new_id) > STRUCTURAL_LENGTH:
		return None, {"error": "errors.value_too_long", "code": 400}
	if new_id == field_id:
		return None, None
	# The rule a minted id meets, "-" among it, by character.
	if not structural_valid(new_id):
		return None, {"error": "errors.invalid_field_id", "code": 400}
	return new_id, None

# do_field_update changes a field's attributes and its id, for the owner's own
# action and a subscriber's forwarded one. Every input is judged before the
# first write, and the writes, the rename among them, go in one transaction
# whose commit sends the event, so a refused request leaves nothing changed
# that subscribers are not told of.
def do_field_update(project_id, project, params):
	class_id = params.get("class")
	field_id = params.get("field")
	if not class_id or not field_id:
		return {"error": "errors.type_and_field_id_required", "code": 400}
	updates, refusal = field_updates(params)
	if refusal:
		return refusal
	new_id, refusal = field_identifier(field_id, params.get("id"))
	if refusal:
		return refusal
	handle = mochi.db.transaction()
	if not handle.exists("select 1 from fields where project=? and class=? and id=?", project_id, class_id, field_id):
		handle.rollback()
		return {"error": "errors.field_not_found", "code": 404}
	if new_id and handle.exists("select 1 from fields where project=? and class=? and id=?", project_id, class_id, new_id):
		handle.rollback()
		return {"error": "errors.a_field_with_this_id_already_exists", "code": 400}
	if updates:
		row_set("fields", "project=? and class=? and id=?", [project_id, class_id, field_id], updates, handle)
	data = {"project": project_id, "class": class_id, "id": field_id}
	if new_id:
		field_rename(project_id, class_id, field_id, new_id, handle)
		data["id"] = new_id
		data["previous"] = field_id
	data.update(updates)
	events_commit(project_id, [{"event": "field/update", "data": data}], handle)
	return {"success": True}

# do_field_delete deletes a field with every reference to it (field_remove), for
# the owner's own action and a subscriber's forwarded one.
def do_field_delete(project_id, project, params):
	class_id = params.get("class")
	field_id = params.get("field")
	if not class_id or not field_id:
		return {"error": "errors.type_and_field_id_required", "code": 400}
	handle = mochi.db.transaction()
	field_remove(project_id, class_id, field_id, handle)
	events_commit(project_id, [{"event": "field/delete", "data": {"project": project_id, "class": class_id, "id": field_id}}], handle)
	return {"success": True}

def do_field_reorder(project_id, project, params):
	class_id = params.get("class")
	if not class_id:
		return {"error": "errors.type_id_required", "code": 400}
	order_str = params.get("order") or ""
	if type(order_str) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	order = [f.strip() for f in order_str.split(",") if f.strip()]
	for i, field_id in enumerate(order):
		row_set("fields", "project=? and class=? and id=?", [project_id, class_id, field_id], {"rank": i})
	broadcast_event(project_id, "field/reorder", {"project": project_id, "class": class_id, "order": order})
	return {"success": True}

# Option helpers
def do_option_create(project_id, project, params):
	class_id = params.get("class")
	field_id = params.get("field")
	if not class_id or not field_id:
		return {"error": "errors.type_and_field_id_required", "code": 400}
	field_row = mochi.db.row("select fieldtype from fields where project=? and class=? and id=?", project_id, class_id, field_id)
	if not field_row:
		return {"error": "errors.field_not_found", "code": 404}
	if field_row["fieldtype"] != "enumerated":
		return {"error": "errors.field_not_enumerated", "code": 400}
	name = params.get("name")
	if type(name) != "string" or not name.strip():
		return {"error": "errors.name_is_required", "code": 400}
	if check_length(name, 100):
		return {"error": "errors.name_too_long", "code": 400}
	colour = params.get("colour") or "#94a3b8"
	icon = params.get("icon") or ""
	if type(colour) != "string" or type(icon) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	if check_length(colour, 20):
		return {"error": "errors.value_too_long", "code": 400}
	if check_length(icon, 100):
		return {"error": "errors.icon_too_long", "code": 400}
	option_id = structural_id(name)
	if not option_id:
		return {"error": "errors.invalid_name", "code": 400}
	if name_held(mochi.db.rows("select name from options where project=? and class=? and field=?", project_id, class_id, field_id), name):
		return {"error": "errors.an_option_with_this_name_already_exists", "code": 400}
	option_id = structural_unique(option_id, lambda id: mochi.db.exists("select 1 from options where project=? and class=? and field=? and id=?", project_id, class_id, field_id, id))
	if not option_id:
		return {"error": "errors.an_option_with_this_name_already_exists", "code": 400}
	max_rank = mochi.db.row("select max(rank) as m from options where project=? and class=? and field=?", project_id, class_id, field_id)
	rank = (max_rank["m"] or 0) + 1 if max_rank else 0
	row_merge("options", ["project", "class", "field", "id"], {"project": project_id, "class": class_id, "field": field_id, "id": option_id, "name": name.strip(), "colour": colour, "icon": icon, "rank": rank})
	broadcast_event(project_id, "option/create", {
		"project": project_id, "class": class_id, "field": field_id,
		"id": option_id, "name": name.strip(), "colour": colour, "icon": icon, "rank": rank
	})
	return {"id": option_id, "name": name.strip(), "colour": colour, "rank": rank}

def do_option_update(project_id, project, params):
	class_id = params.get("class")
	field_id = params.get("field")
	option_id = params.get("option")
	if not class_id or not field_id or not option_id:
		return {"error": "errors.option_id_required", "code": 400}
	option_row =mochi.db.row("select * from options where project=? and class=? and field=? and id=?", project_id, class_id, field_id, option_id)
	if not option_row:
		return {"error": "errors.option_not_found", "code": 404}
	updates, refusal = option_updates(params)
	if refusal:
		return refusal
	if updates:
		row_set("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id], updates)
	update_data = {"project": project_id, "class": class_id, "field": field_id, "id": option_id}
	update_data.update(updates)
	broadcast_event(project_id, "option/update", update_data)
	return {"success": True}

# option_updates(params) -> (updates, refusal): the columns an option/update
# writes, every attribute it names judged before any is written: a name that is
# not empty, and a colour and an icon within their lengths, each text.
def option_updates(params):
	updates = {}
	name = params.get("name")
	if name != None:
		if type(name) != "string" or not name.strip():
			return None, {"error": "errors.name_is_required", "code": 400}
		if check_length(name, 100):
			return None, {"error": "errors.name_too_long", "code": 400}
		updates["name"] = name.strip()
	for key, limit, error in [("colour", 20, "errors.value_too_long"), ("icon", 100, "errors.icon_too_long")]:
		value = params.get(key)
		if value != None:
			if type(value) != "string":
				return None, {"error": "errors.invalid_value", "code": 400}
			if check_length(value, limit):
				return None, {"error": error, "code": 400}
			updates[key] = value
	return updates, None

# do_option_delete deletes an option of a field, for the owner's own action and
# a member's forwarded one, refusing one an item of the field's class still
# holds: those items would keep an option that no longer exists and show as
# holding none. The board offers no Delete for a column in use either.
def do_option_delete(project_id, project, params):
	class_id = params.get("class")
	field_id = params.get("field")
	option_id = params.get("option")
	if not class_id or not field_id or not option_id:
		return {"error": "errors.option_id_required", "code": 400}
	if mochi.db.exists("select 1 from \"values\" v join objects o on o.id=v.object where o.project=? and o.class=? and v.field=? and v.value=?", project_id, class_id, field_id, option_id):
		return {"error": "errors.option_in_use", "code": 409}
	row_remove("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id])
	broadcast_event(project_id, "option/delete", {"project": project_id, "class": class_id, "field": field_id, "id": option_id})
	return {"success": True}

def do_option_reorder(project_id, project, params):
	class_id = params.get("class")
	field_id = params.get("field")
	if not class_id or not field_id:
		return {"error": "errors.type_and_field_id_required", "code": 400}
	order_str = params.get("order") or ""
	if type(order_str) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	order = [o.strip() for o in order_str.split(",") if o.strip()]
	for i, option_id in enumerate(order):
		row_set("options", "project=? and class=? and field=? and id=?", [project_id, class_id, field_id, option_id], {"rank": i})
	broadcast_event(project_id, "option/reorder", {"project": project_id, "class": class_id, "field": field_id, "order": order})
	return {"success": True}

# Hierarchy helper
def do_hierarchy_set(project_id, project, params):
	class_id = params.get("class")
	if not class_id:
		return {"error": "errors.type_id_required", "code": 400}
	class_row = mochi.db.row("select id from classes where project=? and id=?", project_id, class_id)
	if not class_row:
		return {"error": "errors.type_not_found", "code": 404}
	# A comma-separated list of parent classes, "" for the top level alone,
	# and "_none_" (or no list) for none.
	parents_str = params.get("parents")
	if parents_str != None and type(parents_str) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	if parents_str == None or parents_str == "_none_":
		parents = []
	elif parents_str == "":
		parents = [""]
	else:
		parents = [p.strip() for p in parents_str.split(",")]
	row_remove("hierarchy", "project=? and class=?", [project_id, class_id])
	for parent in parents:
		if parent and parent != "":
			parent_exists = mochi.db.exists("select 1 from classes where project=? and id=?", project_id, parent)
			if not parent_exists:
				continue
		row_merge("hierarchy", ["project", "class", "parent"], {"project": project_id, "class": class_id, "parent": parent})
	broadcast_event(project_id, "hierarchy/set", {
		"project": project_id, "class": class_id, "parents": hierarchy_parents(project_id, class_id)
	})
	return {"success": True}

# View helpers

# view_classes_invalid(project_id, csv) -> whether a comma-separated class list
# names a class the project does not have: the junction row carries a foreign
# key, so an unknown id would end the write part-way.
def view_classes_invalid(project_id, csv):
	if csv == None or csv == "":
		return False
	if type(csv) != "string":
		return True
	for class_id in csv.split(","):
		if class_id.strip() and not mochi.db.exists("select 1 from classes where project=? and id=?", project_id, class_id.strip()):
			return True
	return False

# Every view attribute besides its name a view/create or view/update takes. The
# action, its forward and the owner's helpers read this list, so a new
# attribute cannot reach one path and not the other.
VIEW_ATTRIBUTES = ["viewtype", "filter", "columns", "rows", "fields", "sort", "direction", "classes", "border", "show"]

# view_refusal(project_id, params) -> the refusal for the first view attribute a
# view/create or view/update names that is not one, else None. Each is text, so
# no method meets the wrong type; the view's type and direction are ones a view
# has, and each class it lists is one the project has.
def view_refusal(project_id, params):
	for key in ["name"] + VIEW_ATTRIBUTES:
		value = params.get(key)
		if value != None and type(value) != "string":
			return {"error": "errors.invalid_value", "code": 400}
	if check_length(params.get("name"), 100):
		return {"error": "errors.name_too_long", "code": 400}
	for key in ["filter", "columns", "rows", "fields", "sort", "border", "classes"]:
		if check_length(params.get(key), 10000):
			return {"error": "errors.value_too_long", "code": 400}
	if view_show(params.get("show")) == None:
		return {"error": "errors.invalid_value", "code": 400}
	viewtype = params.get("viewtype")
	if viewtype and viewtype not in VIEW_TYPES:
		return {"error": "errors.invalid_view_type", "code": 400}
	direction = params.get("direction")
	if direction and direction not in DIRECTIONS:
		return {"error": "errors.invalid_direction", "code": 400}
	if view_classes_invalid(project_id, params.get("classes")):
		return {"error": "errors.class_not_found", "code": 400}
	return None

def do_view_create(project_id, project, params):
	refusal = view_refusal(project_id, params)
	if refusal:
		return refusal
	name = params.get("name")
	if not name or not name.strip():
		return {"error": "errors.name_is_required", "code": 400}
	viewtype = params.get("viewtype") or "board"
	view_id = structural_id(name)
	if not view_id:
		return {"error": "errors.invalid_name", "code": 400}
	if name_held(mochi.db.rows("select name from views where project=?", project_id), name):
		return {"error": "errors.view_name_taken", "code": 400}
	view_id = structural_unique(view_id, lambda id: mochi.db.exists("select 1 from views where project=? and id=?", project_id, id))
	if not view_id:
		return {"error": "errors.view_name_taken", "code": 400}
	filter_str = params.get("filter") or ""
	columns = params.get("columns") or ""
	if viewtype == "board" and not columns:
		return {"error": "errors.columns_field_is_required_for_board_views", "code": 400}
	rows = params.get("rows") or ""
	fields = params.get("fields") or "title,priority,owner,due"
	sort = params.get("sort") or ""
	direction = params.get("direction") or "asc"
	border = params.get("border") or ""
	next_rank = mochi.db.row("select coalesce(max(rank), -1) + 1 as r from views where project=?", project_id)
	rank = next_rank["r"] if next_rank else 0
	handle = mochi.db.transaction()
	row_merge("views", ["project", "id"], {"project": project_id, "id": view_id, "name": name.strip(), "viewtype": viewtype, "filter": filter_str, "columns": columns, "rows": rows, "sort": sort, "direction": direction, "rank": rank, "border": border, "show": view_show(params.get("show"))}, handle)
	view_lists(project_id, view_id, fields, params.get("classes") or "", handle)
	handle.commit()
	payload = view_payload(project_id, view_id)
	if payload:
		broadcast_event(project_id, "view/create", payload)
	return {"id": view_id, "name": name.strip(), "viewtype": viewtype}

# view_lists(project_id, view_id, fields, classes, handle) writes a view's
# field and class lists, each comma-separated, None leaving that list as it is.
def view_lists(project_id, view_id, fields, classes, handle):
	if fields != None:
		row_remove("view_fields", "project=? and view=?", [project_id, view_id], handle)
		for i, field in enumerate(fields.split(",")):
			if field.strip():
				row_merge("view_fields", ["project", "view", "field"], {"project": project_id, "view": view_id, "field": field.strip(), "rank": i}, handle)
	if classes != None:
		row_remove("view_classes", "project=? and view=?", [project_id, view_id], handle)
		for class_id in [c.strip() for c in classes.split(",") if c.strip()]:
			row_merge("view_classes", ["project", "view", "class"], {"project": project_id, "view": view_id, "class": class_id}, handle)

# do_view_update changes a view, for the owner's own action and a subscriber's
# forwarded one. Every input is judged before the first write (view_refusal),
# and the writes go in one transaction, so a refused request changes nothing.
# An empty name, type or direction leaves the one the view has.
def do_view_update(project_id, project, params):
	view_id = params.get("view")
	if not view_id:
		return {"error": "errors.view_id_required", "code": 400}
	if not mochi.db.exists("select 1 from views where project=? and id=?", project_id, view_id):
		return {"error": "errors.view_not_found", "code": 404}
	refusal = view_refusal(project_id, params)
	if refusal:
		return refusal
	updates = {}
	name = params.get("name")
	if name != None and name.strip() != "":
		updates["name"] = name.strip()
	for key in ["viewtype", "direction"]:
		if params.get(key):
			updates[key] = params[key]
	for key in ["filter", "columns", "rows", "sort", "border"]:
		if params.get(key) != None:
			updates[key] = params[key]
	if params.get("show") != None:
		updates["show"] = view_show(params["show"])
	handle = mochi.db.transaction()
	if updates:
		row_set("views", "project=? and id=?", [project_id, view_id], updates, handle)
	view_lists(project_id, view_id, params.get("fields"), params.get("classes"), handle)
	handle.commit()
	payload = view_payload(project_id, view_id)
	if payload:
		broadcast_event(project_id, "view/update", payload)
	return {"success": True}

def do_view_delete(project_id, project, params):
	view_id = params.get("view")
	if not view_id:
		return {"error": "errors.view_id_required", "code": 400}
	count = mochi.db.row("select count(*) as cnt from views where project=?", project_id)
	if count and count["cnt"] <= 1:
		return {"error": "errors.cannot_delete_the_last_view", "code": 400}
	view_remove(project_id, view_id)
	broadcast_event(project_id, "view/delete", {"project": project_id, "id": view_id})
	return {"success": True}

# view_remove(project_id, view_id) deletes a view: its field and class rows
# first, since both reference the view (their foreign keys), then the view.
# The owner's delete and a replica's view/delete both go through here.
def view_remove(project_id, view_id):
	handle = mochi.db.transaction()
	row_remove("view_fields", "project=? and view=?", [project_id, view_id], handle)
	row_remove("view_classes", "project=? and view=?", [project_id, view_id], handle)
	row_remove("views", "project=? and id=?", [project_id, view_id], handle)
	handle.commit()

def do_view_reorder(project_id, project, params):
	order_str = params.get("order") or ""
	if type(order_str) != "string":
		return {"error": "errors.invalid_value", "code": 400}
	order = [v.strip() for v in order_str.split(",") if v.strip()]
	for i, view_id in enumerate(order):
		row_set("views", "project=? and id=?", [project_id, view_id], {"rank": i})
	broadcast_event(project_id, "view/reorder", {"project": project_id, "order": order})
	return {"success": True}

# Internal: create an object in `project_id`, subscriber-side. Optional `values`
# dict of field id to string travels with the create (used by help to set
# category="bug" / "feature" on tickets); a value the owner refuses creates
# nothing. Returns {"id", "number", "readable", "fingerprint"} or {"error", "code"}.
def _create_project_object(user, project_id, obj_class, title, parent="", values={}):
	if type(title) != "string" or check_length(title, 500):
		return {"error": "errors.title_too_long", "code": 400}
	if type(values) != "dict":
		return {"error": "errors.invalid_value", "code": 400}

	project = get_project(project_id)
	if not project:
		return {"error": "errors.project_not_found", "code": 404}

	title_field_row = mochi.db.row("select title from classes where project=? and id=?", project_id, obj_class)
	title_field = title_field_row["title"] if title_field_row else ""

	# Fill every required enumerated field the caller omitted with its lowest-rank
	# option, as the SPA create dialog does; otherwise the object lands without a
	# status and hides from status-grouped views. Empty values are not sent.
	filled = {}
	for field_id, field_value in values.items():
		if field_value:
			filled[field_id] = field_value
	required_enums = mochi.db.rows(
		"select id from fields where project=? and class=? and fieldtype='enumerated' and flags like '%required%'",
		project_id, obj_class,
	) or []
	for f in required_enums:
		fid = f["id"]
		if fid == title_field or fid in filled:
			continue
		first = mochi.db.row(
			"select id from options where project=? and class=? and field=? order by rank limit 1",
			project_id, obj_class, fid,
		)
		if first:
			filled[fid] = first["id"]

	d = object_create(user, project_id, project, {"class": obj_class, "title": title, "parent": parent, "values": filled})
	if d.get("error"):
		return d

	return {
		"id": d["id"],
		"number": d.get("number", 0),
		"readable": d.get("readable", ""),
		"fingerprint": mochi.entity.fingerprint(project_id) or "",
	}

# object_create(user, project_id, project, params) -> the created object, as its
# owner answers ({"id", "number", "readable", "values", ...}), or {"error",
# "code", "args"}: create an object of params' class, under its parent, with
# its title and values, for user. In a project this user owns it is made here,
# under the write gate a forwarded create meets; in another, its owner makes
# it, and this replica writes what the owner answers. The create action and the
# service event another app sends both run it.
def object_create(user, project_id, project, params):
	if project["owner"] == 1:
		if not check_project_access(user.identity.id, project_id, "write"):
			return {"error": "errors.access_denied", "code": 403}
		return do_object_create(project_id, project, params, user.identity.id)
	result = owner_request(user, project_id, "object/create", dict(params, project=project_id))
	if result.get("error"):
		return result
	title_field_row = mochi.db.row("select title from classes where project=? and id=?", project_id, params["class"])
	title_field = title_field_row["title"] if title_field_row else ""
	if not object_replicate(project_id, result["data"], params["class"], params["parent"], params["title"], title_field, user.identity.id):
		return {"error": "errors.no_object_returned", "code": 502}
	return result["data"]

# Internal: post a comment on an object on behalf of `user`, subscriber-side.
# Returns {"id"} or {"error", "code"}.
def _create_project_comment(user, project_id, object_id, content):
	project = get_project(project_id)
	if not project:
		return {"error": "errors.project_not_found", "code": 404}
	# The paths the comment action takes: made here in our own project, and
	# submitted to the owner of another.
	params = {"object": object_id, "parent": "", "content": content}
	if project["owner"] == 1:
		result = do_comment_create(project_id, project, params, user.identity.id, user.identity.name)
	else:
		result = comment_submit(user, project_id, params)
	if result.get("error"):
		return result
	return {"id": result["id"]}

# Read-only accessibility check for project_id on behalf of user:
# project_subscribe's resolution steps without writing anything; the
# access/check probe proves the owner is reachable and the user holds write
# access. Returns {"fingerprint", "subscribed"} or {"error", "code"}.
def _check_project(user, project_id):
	if not mochi.text.valid(project_id, "entity"):
		return {"error": "errors.invalid_project_id", "code": 400}

	existing = mochi.db.row("select id, owner, server from projects where id=?", project_id)
	# Our own project: the answer is local, under the write gate event_request
	# applies to a forwarded create.
	if existing and existing["owner"] == 1:
		if not check_project_access(user.identity.id, project_id, "write"):
			return {"error": "errors.access_denied", "code": 403}
		return {"fingerprint": mochi.entity.fingerprint(project_id) or "", "subscribed": True}
	subscribed = bool(existing)

	# An unsubscribed caller must resolve the project publicly; a subscriber
	# already knows it (and may have joined a private project the directory
	# does not list), so the directory gate applies only before membership.
	peer = None
	if subscribed:
		if existing["server"]:
			peer = mochi.remote.peer(existing["server"])
	else:
		directory = mochi.directory.get(project_id)
		if directory == None or len(directory) == 0:
			return {"error": "errors.unable_to_find_project_in_directory", "code": 404}

	# Probe the owner even when subscribed: membership proves neither present
	# reachability nor that the write grant survived (access/set replaces a
	# subject's rules, so a downgrade after subscribing is invisible locally).
	access = remote_dict(mochi.remote.request(project_id, "projects", "access/check", {}, peer))
	if not access:
		return {"error": "errors.remote", "code": 502}
	if access.get("error"):
		if access.get("transport"):
			return {"error": "errors.remote", "code": remote_status(access, 502)}
		return {"error": access["error"], "code": remote_status(access, 502)}
	if not access.get("write", False):
		return {"error": "errors.access_denied", "code": 403}

	fp = mochi.entity.fingerprint(project_id) or ""
	return {"fingerprint": fp, "subscribed": subscribed}

# Whether an app/* service event came from the user it acts for. The `from-app`
# wire field is unsigned, so the app.json allowlist constrains nobody; the
# sender identity is authenticated and the callers are self-directed, so require
# sender == recipient.
def _app_event_is_self(e):
	sender = e.header("from")
	return bool(sender) and e.user and e.user.identity and sender == e.user.identity.id


# Service event: another local app asks whether the user could subscribe to a
# project and file objects in it, without changing anything — the read-only
# counterpart of event_app_subscribe. Help calls this when a contribute
# dialog opens, before the user has committed to anything.
def event_app_check(e):
	if not _app_event_is_self(e):
		e.write({"error": "errors.access_denied", "code": 403})
		return
	project_id = e.content("project") or ""
	result = _check_project(e.user, project_id)
	if "error" in result:
		e.write({"error": result["error"], "code": result["code"]})
		return
	e.write({
		"fingerprint": result.get("fingerprint", ""),
		"subscribed": result.get("subscribed", False),
	})

# Service event: another local app asks us to subscribe the user to a project.
def event_app_subscribe(e):
	if not _app_event_is_self(e):
		e.write({"error": "errors.access_denied", "code": 403})
		return
	project_id = e.content("project") or ""
	result = project_subscribe(e.user, project_id)
	if "error" in result:
		e.write({"error": result["error"], "code": result["code"]})
		return
	e.write({
		"fingerprint": result.get("fingerprint", ""),
		"subscribed": result.get("subscribed", False),
	})

# Service event: a local app creates an object as the user. Subscribes first
# (idempotent), creates the object, sets optional values, and appends body as a
# comment. Payload: project, class, title, body (optional), values (optional
# field_id -> value).
def event_app_object_create(e):
	if not _app_event_is_self(e):
		e.write({"error": "errors.access_denied", "code": 403})
		return
	project_id = e.content("project") or ""
	obj_class = e.content("class") or ""
	title = e.content("title") or ""
	body = e.content("body") or ""
	values = e.content("values") or {}

	sub_result = project_subscribe(e.user, project_id)
	if "error" in sub_result:
		e.write({"error": sub_result["error"], "code": sub_result["code"]})
		return

	obj_result = _create_project_object(e.user, project_id, obj_class, title, "", values)
	if "error" in obj_result:
		e.write({"error": obj_result["error"], "code": obj_result["code"]})
		return

	# The object already exists, so a comment failure is not a request failure - an
	# error here would invite a duplicate. The response carries the comment id,
	# empty if it did not attach.
	comment = ""
	if body:
		comment_result = _create_project_comment(e.user, project_id, obj_result["id"], body)
		comment = comment_result.get("id", "")

	e.write({
		"id": obj_result["id"],
		"number": obj_result["number"],
		"readable": obj_result["readable"],
		"fingerprint": obj_result["fingerprint"],
		"comment": comment,
	})

