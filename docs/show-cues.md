# Show cues

Sheetopia can take cues from a show's hub: the hub opens a score, plays a
setlist and turns pages, and is told what is showing at every change, a page
turned by hand included. It answers the family contract `family/1`
([quaternionmedia/hearth](https://github.com/quaternionmedia/hearth),
`docs/contract.md`).

## Turning it on

Settings, then Show Cues.

| Setting | Default | What it does |
|---|---|---|
| Take show cues | off | Answers on this device only, at `127.0.0.1` |
| Answer other devices | off | Answers every device on the network. Cues have no password: anyone who reaches the port can open scores and turn pages |
| Port | 8717 | The port it answers on |

A show that starts Sheetopia itself gives the port on the command line,
whatever the settings say:

    sheetopia --family-port 18750 [--family-host 127.0.0.1]

## What a cue can ask

A cue's `action` holds one of three keys.

| Action | What happens |
|---|---|
| `{"score": {"title": "Blue Bossa"}}` | Opens the score with that title |
| `{"score": {"title": "Blue Bossa", "page": 2}}` | Opens it at page 2 |
| `{"score": {"title": "Blue Bossa", "bookmark": "Coda"}}` | Opens it at that bookmark |
| `{"score": {"title": "Blue Bossa", "url": "http://…/joe.pdf", "sha256": "…"}}` | Opens the score of that title whose file has that hash. If the library has none, fetches the file, checks the hash, adds it under that title and opens it |
| `{"setlist": {"name": "Friday"}}` | Plays the setlist from its first score |
| `{"setlist": {"name": "Friday", "entry": 3}}` | Plays it from its third entry |
| `{"page": "next"}`, `{"page": "previous"}` | Turns the page. In a setlist, `next` on a last page goes on to the next score |
| `{"page": 4}` | Turns to page 4 of the open score |
| `{"page": {"bookmark": "Coda"}}` | Turns to that bookmark of the open score |

Pages, entries and bookmarks count from 1. Titles, names and bookmark labels
match whole, whatever their case. `url` is optional without `sha256`, and
`sha256` without `url`.

A cue that cannot be done is refused with the reason and changes nothing: an
unknown title, a page the open score does not have, a page turn with no score
open. A cue does not interrupt a score being edited or drawn on.

`score` and `setlist` answer 202: the score opens after the answer. A page or
bookmark the opened score turns out not to have is said in the state's `error`.

## What it says is showing

`GET /family/state`, and each event of `GET /family/events`:

    {"member": "sheetopia",
     "cue": {"number": 3, "name": "Second tune", "fired_at": "…"},
     "state": {"score": {"id": "…", "title": "Blue Bossa", "key": "Cm"},
               "pages": {"first": 2, "last": 3, "of": 4},
               "setlist": {"name": "Friday", "entry": 3, "of": 9},
               "error": null}}

`score`, `pages` and `setlist` are null when no score, document or setlist is
open.

## Holding it to the contract

    HEARTH=<a hearth checkout> flutter test test/repositories/family_repository_test.dart

runs `hearth check` against the member, beside its own tests.
