# Design Notes

This file describes the intended behavior of the application. It is a target,
not a description of the current code: see [STATUS.md](STATUS.md) for what
exists and [ROADMAP.md](ROADMAP.md) for the order of work.

## Constraints from the Kea packages

The OpenWrt packages feed provides `kea-dhcp4`, `kea-dhcp6`, `kea-dhcp-ddns`,
`kea-ctrl`, `kea-admin`, `kea-hook-ha`, `kea-hook-lease-cmds`, `kea-lfc`,
`kea-perfdhcp`, `kea-shell`, `kea-uci` and `kea-libs`.

`kea-uci` installs `/etc/config/kea` and a procd init script. The UCI file
holds only four service switches:

```text
config service 'ctrl_agent'
	option disabled '1'

config service 'dhcp4'
	option disabled '1'

config service 'dhcp6'
	option disabled '1'

config service 'dhcp_ddns'
	option disabled '1'
```

The init script starts each enabled daemon directly from
`/etc/kea/kea-<name>.conf`. There is no UCI model for subnets, pools,
reservations or HA. The application therefore cannot store DHCP settings in
UCI and must edit Kea JSON.

## Principles

- Hybrid model: structured forms for common settings, a raw JSON editor for
  everything else.
- Never drop Kea JSON keys the forms do not understand.
- Validate with the Kea binary (`kea-dhcp4 -T`, `kea-dhcp6 -T`, and `-t` for
  DDNS and the control agent) before replacing a config file.
- Back up before every write.
- Never stop dnsmasq or odhcpd implicitly. Show conflicts and give explicit
  controls.
- Keep Kea JSON valid at all times. A reservation the user disabled is moved
  into the subnet's `user-context`, where Kea ignores it. Static leases that
  cannot be expressed as a valid reservation are not copied anywhere: they
  stay in `/etc/config/dhcp`, and the import page says why.
- Write back only what the user changed. The editors keep the original subnet
  object and never rebuild it from the form.
- Check only what the user changed. A file that Kea accepts must stay
  savable even where the editor would be stricter.
- Keep logic out of the pages so it can be tested without a browser: the
  backend in ucode modules, the configuration model in a JavaScript module
  without DOM code.

## Reservations

DHCPv4 reservations support `hw-address`, `client-id` when needed,
`ip-address`, `hostname`, `user-context`, and an enabled state held in the
LuCI model.

DHCPv6 reservations support DUID, MAC address or flex ID (Kea has no
client-ID reservations for DHCPv6), IAID where required, address
reservations, prefix reservations, `hostname`, `user-context`, and an enabled
state held in the LuCI model.

Disabled reservations are stored like this and shown in the editor with the
**Enabled** box cleared:

```json
"user-context": {
	"luci-app-kea": {
		"disabled-reservations": [
			{ "hw-address": "02:00:00:00:00:01", "ip-address": "192.168.1.10" }
		]
	}
}
```

### Moving a reservation to another subnet

The address decides which subnet a reservation belongs to, so typing an
address of another subnet is how a reservation is moved; there is no separate
action for it. The page asks when the user leaves the field, not on every key,
since a half-typed address may lie in a third subnet.

- The row moves as it is, with the object it came from. Keys the form does
  not show, the enabled state and the order of the keys survive.
- Only the form changes. The file is written by the usual save, and
  **Show changes** lists the move before.
- After the move the page shows the tab the reservation is on now, at its
  row, because it has disappeared from the one the user was looking at.
- The target may be any subnet that has a tab, also one of a shared network
  or one just entered, but not one marked for removal. Of overlapping subnets
  the smallest is taken. DHCPv6 addresses must all be in one subnet;
  delegated prefixes need not be in any.
- Two reservations are never merged. When the other subnet has one for the
  client, also a disabled one, the user is sent there to edit it, and the
  reservation on this tab gets the address back that it has in the file. A
  new row has none, and stays as typed.
- Without a yes the row stays as typed, marked as wrong, and the save
  refuses it as it always did.

Kea picks the subnet of a client by the network the request comes from and
then looks for its reservation there. Moving the reservation does not move the
client, and the dialog says so.

## Static lease import

Source: the `config host` sections of `/etc/config/dhcp`, as dnsmasq and
odhcpd read them. One section describes a host for both protocols:

```text
config host
	option name 'laptop'
	list mac '02:00:00:00:00:AA'      DHCPv4 identifier (a list in UCI)
	option ip '192.168.1.77'          DHCPv4 address
	list duid '00030001020000000aaa'  DHCPv6 identifier, hex, optionally %IAID
	option hostid '77'                IPv6 token: the low 64 bits of the address
```

Other options that matter: `enable`, `leasetime`, `tag`, `match_tag`,
`networkid`, `instance`, `broadcast`, `dns`.

### No second copy

The import keeps nothing between runs. Static leases already live in UCI,
which is where OpenWrt keeps such data, so a staging file would only be a
copy that can drift. Each time the page is opened, the backend builds the
list from the UCI sections and the current Kea configuration:

1. Read the host sections, the OpenWrt interfaces and both Kea files.
2. Turn each section into up to two entries, one per protocol.
3. Compare each entry with the Kea subnets and their reservations.
4. Show the result. Nothing is written.
5. On import, write the selected entries to `kea-dhcp4.conf` and
   `kea-dhcp6.conf`. Both files are validated before either is replaced, and
   each is backed up.

To change an entry, the user edits the static lease in LuCI's own DHCP page.
A lease that was imported is recognized in Kea on the next run, so importing
twice changes nothing.

### Mapping

```text
DHCPv4:  mac     -> hw-address
         ip      -> ip-address
         name    -> hostname

DHCPv6:  duid    -> duid (normalized to colon-separated octets)
         hostid  -> ip-addresses: [ <subnet prefix> + token ]
         name    -> hostname
```

The subnet for a token is the only DHCPv6 subnet of `/64` or shorter, or, if
there are several, the one bound to the interface that the host's IPv4
address belongs to.

### Entry states

| State | Meaning | Selected by default |
|-------|---------|---------------------|
| Ready | Becomes a reservation as it is | yes |
| Needs review | Valid, but something is not carried over (lease time, tags, the hosts file flag, an IAID), or the static lease is disabled | no |
| Changes Kea | Kea has a reservation for this client with another address or hostname | no |
| Already in Kea | Nothing to do | - |
| Cannot import | Cannot be expressed as a reservation; the reason is shown | - |

Reasons for "Cannot import":

- no MAC address or no DUID (dnsmasq can match a host by name, Kea cannot);
- no address, an invalid address, or `ip 'ignore'`;
- an invalid or truncated DUID (for example `00`), an invalid token;
- several MAC addresses or DUIDs for one address: Kea reserves an address for
  one identifier;
- an address outside every Kea subnet, or no subnet to place a token in;
- an address that Kea already reserves for another client;
- two static leases with the same identifier or the same address;
- a missing or unparsable Kea configuration file.

A disabled static lease that the user selects is imported as a disabled
reservation, in the subnet's `user-context`, where the DHCP editors show it
switched off.

## High availability

A tab of the DHCPv4 and DHCPv6 editors, offered when
`/usr/lib/kea/hooks/libdhcp_ha.so` is installed or the file already has an
entry for it. The settings live in the `hooks-libraries` entry of the hook,
one per daemon.

Fields:

- enable: adds or removes the entry. Enabling also adds an entry for
  `libdhcp_lease_cmds.so` if there is none, because the servers exchange
  leases with its commands;
- mode: hot standby, load balancing, passive backup;
- the name of this server;
- peers: name, URL, role, automatic failover;
- heartbeat delay, maximum response delay, maximum ACK delay, maximum
  unacked clients, synchronization timeout; the placeholders are the values
  Kea uses when a field is empty;
- send lease updates, synchronize leases;
- additional parameters: every other key of the relationship as a JSON
  object.

Rules of the form:

- Nothing is written unless something on the tab changed. Then the
  relationship is merged: known keys keep their place, unknown keys of a
  peer are kept, a number is removed when its field is emptied, and a switch
  is written only when it was moved, never to spell out a default.
- The form edits one relationship. A file with several is not touched and
  the tab says where to edit it.

### What the hook takes and refuses

Measured with `kea-dhcp4 -T` and `kea-dhcp6 -T` of Kea 3.0.4. `-t` accepts
everything in the first list except the last item, because it does not load
hooks.

Refused:

- no `this-server-name`, or one that no peer has; no `mode`, or an unknown
  one; an empty list of relationships;
- a peer without `name`, `url` or `role`; an empty or repeated peer name; an
  unknown role;
- a host name in a peer URL (the hook resolves nothing); an `https` URL
  without TLS configured; a URL without a scheme;
- any mode without a primary, or with two;
- hot standby without a standby, with two, or with a secondary;
- load balancing without a secondary, with two, or with a standby;
- passive backup with a standby or a secondary;
- `delayed-updates-limit` other than 0 outside load balancing;
  `wait-backup-ack` set in hot standby or load balancing;
- negative numbers, and values of the wrong JSON type;
- two relationships with the same `this-server-name`;
- a hook library outside `/usr/lib/kea/hooks`.

Accepted, some of it surprisingly:

- a setup without the lease commands hook;
- two peers with the same URL, a URL without a port, with port 0 or with a
  path. Without a port the pair does not work, although nothing says so:
  a server listens on a port chosen at random and connects to port 0 of its
  partner, and both end up in the state partner-down. Measured with two
  servers. The form asks for a port for that reason, the one check that
  goes beyond what the hook refuses;
- a heartbeat delay longer than the maximum response delay;
- unknown keys in the relationship;
- passive backup with a primary and no backup;
- this server in the backup role;
- IPv6 addresses in brackets;
- two relationships with different names for this server.

The form checks what it has fields for and leaves the rest to the hook,
whose message is shown when a save is refused.

### At run time

With multi-threading, the default, the DHCP daemon itself listens on the URL
of this server; the control agent is not involved. `kea-dhcp4 -T` works
while a daemon with the same configuration is running.

Optional integration with [`ha-cluster` from the woffko fork](https://github.com/woffko/openwrt-ha-feed) (detect it, read peers and node names,
offer a fill-in) stays open. The OpenWrt 25.12 repositories have no such
package; the owner's own feed has one, with a read-only call for exactly
this data. The intended split: `ha-cluster` offers the data, this
application writes the Kea files, and neither depends on the other. See
roadmap milestone M9.

## Runtime view

What Kea is doing, without changing anything.

- **Version**: asked from the first installed daemon (`kea-dhcp4 -v`).
- **Log**: the Kea messages of the system log (`logread`), the last thirty,
  split into time, daemon, severity and text. `logread` counts before it
  filters and takes no alternatives in its pattern, so the backend filters
  and cuts the tail itself. It asks only for the last 5000 messages first,
  then for the last 50000, and for the whole log only when those hold too
  few of Kea's: a router of the owner kept 50 MB of log, which `logread`
  took five to seven seconds to pass on, against 0.13 seconds for 5000
  messages. The Overview page is shown without waiting for the log and the
  check of the files; their sections fill in when they arrive. What is
  there depends on the loggers of the
  configuration: everything with `"output": "syslog"`, little with the log
  file that the configuration files shipped with Kea name. The page
  therefore also says where each installed daemon writes its log when that
  is a file, and whether the directory of that file exists.
- A message reaches the system log in one of two shapes: written to syslog
  by Kea, or printed by the daemon and passed on by procd with Kea's own
  time in front. Both are split; the severity shown is the one Kea gave,
  not the level procd logged the line with.
- **Leases**: read from the lease files of the memfile backend.

### Lease files

Taken from the Kea 3.0.4 sources (`memfile_lease_mgr.cc`, `csv_file.cc`) and
checked against files Kea wrote for a test client.

- A lease file is a journal. Every change of a lease appends a row; the
  last row for an address is the one that counts. For DHCPv6 the address
  and the lease type together name a lease.
- The columns are found by the names in the header line, so a column added
  by a later Kea version does not shift the others.
- A comma inside a value is written as `&#x2c`.
- State 0 is a lease in use, 1 an address a client declined, 2 a lease that
  ran out and was reclaimed, 3 a released lease, 4 a registered address. A
  released lease is first written with a lifetime of 0.
- The page shows states 0, 1 and 4 with a lifetime above 0 that has not run
  out, counted from the clock of the router.
- The lease file cleanup works with several files. Kea loads the result of
  the last cleanup (`.completed`), or its two inputs (`.2`, then `.1`) when
  it did not finish, and then the file it is writing. The backend reads
  them in the same order.
- The file name comes from `lease-database` in the configuration, with the
  default of the daemon (`kea-leases4.csv`, `kea-leases6.csv`) in
  `/var/lib/kea`.

## Raw editor

For `kea-dhcp4.conf`, `kea-dhcp6.conf`, `kea-dhcp-ddns.conf` and
`kea-ctrl-agent.conf`:

- JSON syntax check in the browser while typing; a text that is not JSON is
  not sent. A file that uses Kea's `<?include ?>` directive is not checked
  in the browser, because only Kea can read it;
- backend validation with the Kea binary before save;
- backup before save and restore from backup;
- a view of the changed lines before saving.

## Changes that are saved and not applied

**Save** writes the file and leaves Kea alone. Until `0.17.4` nothing but the
message after the save told that, and **Save & Apply** without a further change
said that there was nothing to save, and applied nothing. A user met both on
2026-12-28.

LuCI shows its own changes at the top of every page, as "Unsaved Changes",
with a dialog that applies them or takes them back. Kea's files are no UCI
files, so LuCI does not know of them. The application adds a note of its own
beside that, "Unsaved Changes: Kea", with the same three buttons:

- LuCI loads what is in `htdocs/luci-static/resources/preload/` on every page.
  The file there asks `getWaiting`, one call, and shows the note. The dialog is
  loaded when somebody opens it. LuCI remembers the list of these files for
  the session, so the note is seen after the next login. All themes of LuCI
  have the element `#indicators` for such notes, and the pages of `luci-rs` do not:
  each runs in a frame of its own there, may call only what the access list of its
  own application names, and a call beyond that is reported to the user as blocked.
  Without the element the pages of Kea have the note above their content, since
  their messages point to it, and other pages ask nothing.
- Before the backend replaces a file whose daemon runs, it keeps the text the
  daemon runs with, and the time since the start of the system, in
  `/var/run/luci-app-kea/waiting/`, for root only. Of several changes the first
  one counts. The note is good as long as the process is older than it, and
  the daemon does not say that it read its configuration since. So it goes by
  itself when Kea is started again in any way. Kea says how long it runs and
  how long ago it read its configuration. The difference of the two does not
  change when the clock is set, so that is what is compared. After a
  `config-set` it changes as well, though the file was not read: then the
  configuration Kea has is compared with the file, as for a pair. When it has
  neither that of the file nor the one of before, the note stays, and says that
  nobody knows. It stays as well when the file has the text of before again,
  since Kea does not have it then.
- Kea is asked through the socket of the configuration it runs with, which is
  not the one in the file when the change was about the socket. Without an
  answer there it is asked at the one in the file. Kea does not
  open its socket again after a `config-reload` or a `config-set` that names
  the same one (measured with 3.0.4).
- A daemon that is switched on or off waits likewise, when procd has it
  otherwise.
- **Save & Apply** applies what waits, whether there is something new to save
  or not, on each page that has the button.
- It does so as well when the daemon of the file does not run, and then tells
  that this one has to be started. With nothing left that waits, such as
  switches set back to what Kea runs with, nothing is restarted. **Reserve IP**
  applies nothing when its daemon does not run. When it does, the reload is for all
  daemons, as any other.
- On a node of a pair that is also what only the service of the pair knows of, such
  as a file changed by hand.
- A switch that was set by hand before, and is set so once more on a page, waits
  when the daemon is not as the switch says.
- From the click on **Save** or **Save & Apply** until all is done the page takes
  no input (`inert`). It shows the saved file then, and anything typed in
  between would be gone. Dialogs and the top of the page are not part of that.
  A second click cannot be told from a wish to save something new otherwise.
- **Revert** puts the text back that Kea runs with, and the switches. The
  file that was saved goes to the backups. All that was shown is taken back, or
  nothing: when something else waits by now, or Kea does not take one of the
  texts any more, nothing is done.
- The text Kea runs with is kept after a Revert, although nothing waits then:
  Kea was not started again, and the file is younger than its start now. Without
  that text nothing would prove what Kea has when the next change is made, and
  that one could not be taken back. Until Kea is started again each page asks
  once more what it runs with, which takes some milliseconds.
- What a user takes back on a node of a pair is no edit of that moment. It has
  the time of the change it takes back, so that whatever the partner changed
  since goes on counting. The backend leaves a note for the service of the pair
  in `/var/run/luci-app-kea/taken-back`. When the partner made the same change
  and applied it, that is not undone: the node takes it from there again. The
  partner says so itself (`made`). That it runs the version is no sign, as it
  may never have had another one, and one that only saved something else for a
  while, and has the text it ran with again, has made no change by that: it goes on
  as before, when that text was a change of its own, too. When its
  daemon died of the change, it gets the former file. A socket that was missing
  before is no such death.
- What this leaves open: when a change of both nodes was changed once more here,
  only saved, and is then taken back, both changes go. The partner loses the
  one it had applied. It is in a backup there, which the pages name: a node
  tells of its own change also when a later version brings back what was before
  it, and names the backup with what was in force. When a change that was only
  saved on top of it goes as well, both are told. It is not told when the other
  node had another text in force itself before: then somebody put that back on
  purpose. That node says so (`anew`).
- When the file had been changed before, by hand or before an update, and
  nobody had applied that, the text of before is not the one Kea runs with.
  The dialog says so then, and offers no Revert. It does as well whenever
  nobody can tell, and when there was no file before. The text of before
  counts as the one Kea has when something proves it:
  - Kea has read no configuration since its start, and the application had it
    started with that very file, or the file is older than the process, by a
    whole second at least: the time of a file is in whole seconds.
  - Or Kea got a configuration since, the file is not younger than that, and
    what Kea says of it has every value of the file, and no subnet, client or
    option beyond it. The time is needed as well: a value that somebody took
    out of the file looks like a default of Kea. Kea writes some values in a
    way of its own, so this proves something only when it fits.

  "Since its start" goes by what Kea says. A slow router may need seconds until
  Kea reads its file, which looks like a second reading. Then the time of the
  control socket tells: Kea opens it near the end of the first one, and only
  the leases are loaded after that (measured with 3.0.4). When these take
  seconds, the second way is left. A process that is younger than half a minute and does not answer yet may read the new
  file still, so nothing is proven.

  The kernel counts the start of a process from the start of the system. When
  the clock was set since, that gives another time than the clock of the file
  had. So the file with the number of its process counts, which Kea writes
  before it reads its configuration, and without it the age Kea tells of
  itself.

  What this leaves open: a configuration that somebody sends with `config-set`
  within some two seconds of the start, before the application looked once,
  passes for the file.
- procd leaves a daemon alone at a reload whose file is the one it was started
  with (measured), whatever Kea got since. So the backend looks after each
  reload whether a daemon with a change that waits is still the same process. It
  gives such a one six seconds, one more than procd does before it ends a process
  that hangs. Those that were left alone go back to the page (`left`), and
  their change goes on waiting. The page has Kea started again then. On a node of
  a pair whose partner cannot stand in the user is asked before, as for any
  restart, and told when it is not done.

  A press on Start is no wish to end a Kea that runs, so no restart follows it.
  The page says that the change still waits. For a daemon that runs, a start is
  the same to procd as a reload: it starts that one again when its file is
  another one. So Start asks what Reload asks.

  The service of a pair knows of a daemon that runs with another file also when
  the change was made and read without this application, and leaves no note. Such
  a one is looked after in the same way, as long as it is the process that the
  service has seen. What the page looks after, the service
  leaves alone: it does not send `config-reload` to it, also not later, until
  somebody asks again or the file is another one.

  The backend sent `config-reload` and `SIGHUP` to such a daemon for a while,
  before any release. That is no way: with high availability a server that is
  alone does not serve for a minute after it, and the signal ends a process
  that has not read its first file yet, or reaches others when the process has
  just ended.
- While a daemon is stopped nothing waits, since its next start reads the file.
  The message after a save says that it has to be started, and so does
  **Save & Apply**.
- A user who may only read sees that something waits, and not what.
- Two texts that are too large for one answer, see
  [the size of an answer](#the-size-of-an-answer), are not shown, and the dialog
  says so. They can be applied and taken back like any others.
- The dialog applies what it shows. When something else waits by the time of the
  click, nothing is applied, and it opens again with that.

LuCI has one dialog, and tells nobody when another one takes its place or
something hides it. A question of the pages counts as answered with no then: the
page would stay locked for ever, and a yes to a question that nobody sees is
none. The dialog of the changes that wait does not open over such a question.
Kea may have been stopped while the question stood there, and a reload would start
it. How that is kept from happening is told below.

A reload is for all daemons, whichever page asks for it. procd starts each one
again whose file has changed, whoever changed it. So before every reload, start or
restart from the pages, the file of each daemon that runs and is to go on is
checked. The user is asked when Kea refuses one, when it has a setting Kea does
not start with, and when it could not be checked: without an answer in time, or
with a file that is too large to be sent. That is so on each page and for each
daemon, and also when the file was changed by hand, of which there is no note. A
file that was saved a moment before was checked then, and is not checked again. A
daemon that runs already with such a file is asked about each time, and one that is
switched off is not: it is to stop. The checks take as long as Kea does for them.
Afterwards the page looks at every daemon that ran before.

When Kea is stopped meanwhile, on this page or in another tab, it is not started
again. A look of the page is not enough for that: between it and the command there is
always room for a press on **Stop**. So the command says whether it is for a Kea that
runs ("running" of `setInitAction`), and the backend looks right before it carries it
out, and answers "stopped" otherwise. `rpcd` does one call after the other, so nothing
from a page can come in between. The page says so when Kea ran at its first look. It does
not when Kea was stopped from the start, which **Start**, **Restart** and **Reload** on
the Services page then start, nor for a **Start** or **Restart** there that got a yes to
a question, since that is the later word. `stop` in the backend comes back only when the
daemons have ended (six seconds at most, `procd` kills one after five): the init script
does not wait for them, `procd` lists one that is ending as running, and starts it again
at a reload. A stop from a shell comes back at once, so there these few milliseconds
remain. The service of a pair does not use "running", since its reload also brings back
a daemon that ended with a version of the partner. A **Stop** on the node that takes
such a version, in the second in which Kea checks it there, is undone, as in `0.17.4`.

Kea takes texts that the JSON reader of ucode does not: with an include directive,
with several commas in a row, or with a number such as `.5`. In these the settings Kea
does not start with are found all the same: the comments go, the included files take
the places of the directives, the commas and the numbers outside of strings are written
as the reader wants them, and it gets the whole. With half a megabyte this takes up to
half a second on a PC, so it is done only for a text that Kea has accepted, and not for
the list of what waits, which every page asks for.

LuCI waits 20 seconds for an answer, and a router can take longer to check a
large file. The page says so then, instead of nothing: the file may have been
written all the same. A question without an answer is no answer either: a page
does not say of a service that it is stopped, nor ask Kea to read its files,
when it was not told what runs and what waits.

A call can fail in more ways than one, and LuCI tells them apart by a number only. For
a call that changes something the page says what became of it:

| What comes back | What the page says |
|-----------------|--------------------|
| no answer in 20 seconds, a lost connection, an error of the web server or of `luci-rs`, ubus 7 and 10 | The router may still carry it out. |
| ubus 5: the method was done, and its answer is missing or too large | It is carried out. |
| ubus 9: an error in the method | A part of it may be done; look in the log. |
| no permission, an expired login, or a call the router did not take (ubus 1 to 4, 6 and 8, and the codes of `uhttpd` for a bad request) | Nothing was changed. |

LuCI passes a number of ubus on to the page as an error only when the call is declared
with `reject: true`. Without it the page gets an empty answer, and until `0.17.5` the
pages took that for a "no": "Failed to save", for a file that was written. Every
call has it now, and a test looks for one without. What was saved before stays told as
saved when the reload after it fails, a file as well as a switch. A page whose save got no
answer remembers the text and the revision that save was made from. It can be carried out
later, but only while the file is at that revision, and a file is at each revision once. So
when a later save is refused because the file was changed, the page looks what is in it, and
goes on when that came of its own saves alone, one after another from the revision it goes
by. Anything else was written by somebody else, and it says so. What a page remembers ends
with the page: one that is loaded again by the browser knows nothing of a save before.

The same goes for a file that did not arrive: the page says so, and shows no
form. An empty one would replace the whole file at the next **Save**. The other
pages say "unknown", or that no answer came, and not "No", "Missing" or "no
leases", and what is asked for again and again stays as it was.

A daemon that does not start with its file ends a moment after procd has started
it. So Services looks two seconds after a start, a reload or a restart, and
names the daemons that are switched on and do not run.

`uhttpd` takes at most 64 KB in one call (measured: 65,200 bytes pass, 65,600 do
not), and closes the connection otherwise. A file of more than some 47 KB, or
about 400 reservations, cannot be saved from the pages for that reason. The page
measures it before, and says that nothing was saved and that the file has to be
changed on the router. Sending a file in pieces is on the
[roadmap](ROADMAP.md).

A file somebody changed by hand, or a script, is not told: nobody has what was
in it before. In a pair the nodes do tell it, from what Kea itself says, see
[One configuration for a pair](#one-configuration-for-a-pair). The pair does not
rely on these notes, nor do they on the pair.

## Validation

There are two layers, and the second one decides.

1. **In the browser**, for the structured editors. The model checks the
   values the user changed and names the tab and field of each mistake, so
   the user does not have to map a Kea parser message back to a form field.
   [STATUS.md](STATUS.md#what-the-editors-check) lists the checks. They were
   written from measurements of what `kea-dhcp4 -t` and `kea-dhcp6 -t` of
   Kea 3.0.4 accept and refuse, not from the documentation alone: Kea takes
   a reservation without an address, a five-octet MAC address and
   overlapping subnets, and refuses a MAC address written with dashes, bare
   text as a client ID and two pools that overlap.
2. **On the router**, for every write: a JSON parse and the Kea binary's
   own configuration test, for the DHCP daemons the one that loads the hook
   libraries (`-T`). Nothing replaces a file without passing it.

Semantic checks are not repeated in ucode. The Kea binary already refuses
what they would refuse, and a second implementation of the same rules would
only drift from the first.

Still open: a general check that the daemon can actually start with the
file. The Kea binary's test does not open sockets or interfaces.

### What the check accepts and the daemon refuses

Two settings are known to pass the test of Kea 3.0.4, also with `-T`, and
to stop the daemon when it starts: a lease file whose directory is not
`/var/lib/kea`, and a log file whose directory is not `/var/log/kea`. Kea
compares the text before the last slash of the name, so a subdirectory and
a doubled slash are refused too; a name without a slash is fine. The lease
file is not looked at when `persist` is false, and with `"persist": true` written
out `-T` refuses it already (measured with 3.0.4). Only the DHCP daemons are
affected: `kea-dhcp-ddns` and `kea-ctrl-agent` refuse such a log file in
their test.

The backend looks for these two settings in every file that passed the test
and returns them as warnings: with the result of the test, with a file that
is read, and with a save or a restore.

- **A warning is not a refusal.** The rule was measured with one Kea version
  on one build. Another may allow other directories, and an environment
  variable (`KEA_DHCP_DATA_DIR`) moves the lease directory. A file Kea
  accepts stays savable.
- **Applying is asked about.** When Save & Apply would reload a running
  daemon with such a file, the page asks first. The file is saved by then;
  with the answer no the daemon keeps running with what it has, and the
  page shows the warning for the file from then on.
- **The backend names the setting, the page words it.** A warning is a code
  with the value and the directory, so that the text can be translated.

### A daemon that runs without listening

Kea opens its sockets when it starts, once. On OpenWrt it is started at
boot at a point where the bridge may not be running and the IPv6
link-local address may still be tentative. It then opens nothing, says so
in its log and in `status-get`, and stays that way; procd sees a running
process. Two members of `interfaces-config` make it try again:
`service-sockets-max-retries` and `service-sockets-retry-wait-time`.

- The pages write 60 and 2000 when they make Kea listen on a device it did
  not listen on and the file has neither value. Not when the user set or
  cleared one of the two fields in the same save.
- A file that names interfaces and has no retries is warned about wherever
  the result of the check is shown. This is a second kind of warning: the
  daemon starts, but may not listen. Save & Apply does not ask about it,
  since a reload with such a file does no harm.
- Overview and Services ask each DHCP daemon that procd runs for its
  `status-get` and show the state of the sockets with Kea's own words.
  "Failed" is an alarm at the top of Overview. Kea says "failed" when one
  socket could not be opened, also while it listens on other interfaces,
  so the pages say "could not open all of its sockets" and leave the
  interface to Kea's message. The same state arises when
  another DHCP server holds the port, so the advice names both cures: the
  retries for the boot, and switching off the other server's DHCP.
- A reload does not help a daemon in that state, because procd restarts a
  process only when its file changed; the page says to restart.

The control socket is the one named in the file of the daemon
(`control-socket`, or the first unix socket of `control-sockets`; a name
without a directory is in `/var/run/kea`). Connecting and waiting for the
reply are limited to a second and a half each.

### The state of high availability

`status-get` also carries, per relationship, the mode, the role and state
of this server, and the role and last known state of the partner. The
pages show them in a sentence. While a pair starts, Kea switches the DHCP
service of a server off until the servers have synchronized; that is shown
as "not answering at the moment", not as a failure. Without high
availability, a switched-off DHCP service is a failure: only a command does
that.

### Peers from a cluster

[`ha-cluster` from the woffko fork](https://github.com/woffko/openwrt-ha-feed), a package outside the OpenWrt repositories, runs VRRP and
knows the nodes of a cluster. Its call `ubus call ha-cluster nodes` returns
this node and its peers, each with a name that is the same on every node,
the address the partner reaches, and a role suggested for hot standby. A
peer that only takes part in VRRP is left out; without a partner, or
without the package, nothing is offered.

The pages make that call themselves, and the ACL of the application names
it. The backend made it at first, and must not: it runs inside rpcd, and
the object `ha-cluster` is served by rpcd as well, through the plugin of
`luci-app-ha-cluster`. rpcd handles one call at a time. A call it makes to
one of its own objects is answered only after it has given up, 30 seconds
later, and nothing else is answered meanwhile: every page of LuCI waits.
On a router without that plugin the call failed at once, which is why it
went unnoticed until a pair with `ha-cluster` was run. The rule that
follows: the backend calls no ubus object that rpcd may serve; a test reads
the sources for that.

The button on the tab puts the node names into "This server" and the list
of peers, builds the URLs from the addresses with a fixed port per protocol
(8001 for DHCPv4, 8002 for DHCPv6), and turns the suggested roles into
those of the chosen mode (the standby of hot standby is the secondary of
load balancing and a backup of passive backup). A peer of the form with the
name of a node keeps its other keys. It saves nothing.

The split between the two packages: `ha-cluster` knows the nodes and, by
the owner's word, opens the firewall for the ports; this application
writes the Kea files. Neither depends on the other.

### One configuration for a pair

The nodes of a pair stand in for each other, so they have one
configuration, and a difference between them is a fault. Kea's own high
availability exchanges leases, not the configuration.

**What is shared.** The content of the four Kea files and the switches of
`kea-dhcp6`, `kea-dhcp-ddns` and `kea-ctrl-agent`. The switch of
`kea-dhcp4` belongs to `ha-cluster`, which decides whether Kea or dnsmasq
serves. Two things say which node it is, and stay its own:
`this-server-name`, and the node's own addresses in `interfaces`. In the
shared configuration a mark stands for them (`@this-node`,
`br-lan/@192.168.1.0/24`), and every node puts in what is its own. A node
that has no address in that network, has it with another mask, or is not
among the peers, refuses the file with that reason. The mask matters: with
another one the node's own file would give another mark, which looks like an
edit, and the nodes would hand the file back and forth for ever. For the
same reason a node looks, before it writes a file, whether that file would
be the same version when it is read again. The addresses are those of the
node: the virtual ones of `ha-cluster` do not count, also not a link-local
one that `keepalived` put on the interface. An unchanged local file
whose address no longer maps to the same network waits for the interface
to recover. If several local addresses match, the node needs a selection
in its current file.

A node knows its name by its addresses, from the URLs of the peers, and
remembers it for the time in which its interfaces come up. The name in its
file comes last, since a file copied from the partner has the partner's. It
does not count when another node goes by it already: a node that has nothing
else says nothing in the pair and takes nothing, and its pages say why. The
host name does not tell two nodes apart, as every router starts with the
same one. A file with the partner's name is put right when the node takes a
version, and is refused as an edit or as the source of a pair. An explicit
`server-id` of DHCPv6 and the paths of certificates are shared as they are:
the files have to have the same path on both nodes, with each node's own
content.

**Noticing an edit.** Nobody reports one. The service `kea-pair` looks at
the files every two seconds, by their time and size and by the time of their
last change of any kind, and reads them when one of those changed. Whoever
writes a file can give it the time it had before (`touch -r`, `rsync -t`), but
nobody can set the other one. When that time is the present second, or comes
round again after the clock was set back, there may have been two changes in it,
and the contents tell. What differs from the version the node had in force is an
edit, whoever made it: a page, the import, another package, an editor over
SSH. What is compared is the meaning: white space, comments, the order of
keys and the order of the peers do not count.

**From an edit to both nodes.** The node where a file was changed has its
own Kea check it and puts it into the shared state as a new version. The
other node takes it when the first one runs with it: it checks the file with
its own Kea, saves it with a backup, reloads, and waits up to a minute for
Kea to come up and high availability to settle. If that fails, if a socket
does not open that was open before, or if the servers no longer reach each
other although the partner's node is there and its server runs, it puts the
former file back, reloads again, and says why. A server that does not find
its partner may also stay in its start for ever, which is the same case.
Before replacing the file the service pins the backup and writes a trial
record with the revision of the temporary file. A failed journal write
cancels the replacement. Recovery checks the revision under the
configuration lock and preserves subsequent edits. Restoration records its
own target revision before rename. A failed restore stays visible and blocks
another trial until it can be resolved.

A change that is saved and not applied stays on its node; the pages of
both say that it waits. `/etc/init.d/kea reload` has every daemon read its
file that changed, so a node with such a change takes nothing for the other
daemons either until it is applied: it would apply a change its user held
back. The same holds for the switches of the daemons, since that reload
starts and stops them by `/etc/config/kea`. A switch counts as applied when
procd keeps an instance of just the daemons that are switched on; one that
ended by itself still has one. With Kea stopped altogether there is none to
go by, and what was said of the same switches before holds.

What holds a node back is the file on its disk, and not what the node says
about that item. When the partner saves a later change of the same file, the
item is the partner's from then on, and the node waits for it, but its own
saved file is still there, and the next reload would apply it. A daemon that
is off takes a file at once, since there is nothing to reload, except when
the author has only saved it: the daemon would start with it.

**Whether Kea has read a file.** Kea does not say which file it runs with.
What there is instead, in the order in which it counts:

1. The hash of what Kea runs with (`config-hash-get`). It is the same after
   every start with a file, so the one Kea had with this very file proves
   it. It is also the same for two files that mean the same to Kea, such as
   another order of the reservations or a default written out (measured with
   3.0.4). So the hash of another file proves that this one was not read,
   but only while the process is the same.
2. The note the application leaves with every reload its init script
   accepted: the revision of each file, and the time since the start of the
   system in fractions of a second, as the kernel has it for the start of a
   process. A process that was started after a note on just this file has
   read it. One that was started within ten seconds after a note on another
   file is that of the note: the file was changed once more since, and that
   change is only saved. Kea may run with it all the same, since a process
   opens its file a moment after its start, on a slow router some seconds
   later. Nobody asked for that, so it waits for Save & Apply like any other.
   When that change is taken back, the file is the one of the note again, and
   nobody knows by then what was in the other one: Kea may have all that is in
   the file and a pool more. So Kea is asked to read it once, as under 4. A
   process that is older than the note was left alone by procd, as when
   somebody presses Apply twice: it was started with the contents of the
   note, or is about to be replaced, and a later change is only saved.
   Only what such a process read more than ten seconds after its start was
   somebody else's doing. `0.17.0` left the hash of the contents out of the
   revision. Such a note proves nothing, since an edit made in place in the
   same second looks the same. When the version comes from another node or
   runs on one, it is no edit somebody holds back, and Kea is asked as under
   4.
3. The time. Kea says how long ago it last read a file, in whole seconds.
   After a reload from elsewhere that is compared with the time of the file.
   Kea counts by the clock of the system: set back by a minute, it said to
   have read its file in 57 seconds from now, and a minute later a file that
   was saved after that step looks like one it has read. So the service
   compares the clock with the time since the start of the system every two
   seconds, and keeps when it was set and by how much, for the last twenty
   times. With that every time by the clock, of the file and of Kea, turns
   into one or more times since the start of the system: a clock that was set
   back shows the same time twice. A change counts as read only when it came
   first in every way in which both can have been. What the service saw at an
   earlier look counts too: Kea had not read the file then, and how long after
   its start it read one does not depend on the clock. When it was set back in
   between, two readings can seem to be as long after the start, and then the
   hash Kea gives for what it runs with tells them apart. Of what was before
   the first look, the age Kea gives for itself has to tell, which the kernel
   counts without the clock. A slow router needs some seconds before Kea
   begins to count, and that looks like a clock that was set back. Nobody can
   tell the two apart, and a change that this leaves in doubt waits for Save &
   Apply. The service also keeps between which two of its looks a file became
   another one, as it goes by its revision. Only what the clock was in that time
   counts for the change. When it was set for a moment, and set back before the
   next look, the file has a time that the clock never showed: then the change
   came at any time between the two looks. A file that was there at the first
   look, with a time the clock never had since, is older than that. It counts as
   read by what Kea was seen to read later, or by a process that was started
   later. Two steps before the first look, one back and one forward again, leave
   no trace when the file was saved between them: it looks older than it is.

   Kea also takes a configuration without a file (`config-set`), and gives
   the time of that as the one of its last reading (measured with 3.0.4). So
   when a process goes on that was started before the change, the service asks
   for what Kea runs with, once for each reading, and looks there for what the
   change brought and took away. It knows that from its copy of the file Kea
   ran with before; without that copy, as after an update with a change that
   waits, the change waits for Save & Apply.

   A value counts with the place it is in: the subnet, pool, client, class or
   option it belongs to. The same timer in the next subnet says nothing. Nor
   does a value that Kea also says of the server or the network around it:
   every subnet inside has that one, with the change and without it. Kea was
   given something else, and the change waits, when an old value is still in
   the place of a new one; when what was taken away is still there although Kea
   has another value further outside; when a subnet, a client, a class or a
   number of the change is not there or not gone; or when half of what the
   change brought is missing. A single text that is missing proves nothing, since Kea writes some in a way of its own: `RFC 6440` options with
   the one it adds, whole blocks as prefixes, addresses in their short form.
   Which these are was measured with 3.0.4, some 150 kinds of change for
   each server, each of them read from the file. The test `target/answer.uc` keeps the most common
   ones, read and not read. A member that only repeated a default is there
   still when Kea has read the file without it. The hash is the same then,
   too, so such a change waits when nothing but `config-reload` came after it.
4. Kea itself. A reload from elsewhere in the second of the edit or the next
   one may have come before it or after it, as when a script writes the file
   and reloads Kea. The same goes for a process that was started in the
   second of the edit, however long it took to get to its file, unless what
   it runs with shows the change. Nobody can tell, so the service sends
   `config-reload`, once, when the partner can stand in. Its answer proves that the file was
   read. Kea may need longer than the second and a half the service waits for
   it. Then a reading since the command proves the same, and without one Kea is
   told twice more, half a minute apart. The same is done five seconds after a
   reload that was asked for through the application and of which nothing
   shows: procd may have swallowed it. A page that waits for its reload looks after
   that itself, and asks the user. This goes for every daemon that would
   hold the node back, also while its own item is a version of the partner.

Each look begins with what the last reload proves, for every daemon. The next
reload takes the place of its note, be it for another file, and a file that is
not looked at because a version of the partner waits would lose its proof.

What is not proven is shown as not applied, and Reload on the Services page
settles it. Beyond that question the service does not compare the
configuration Kea returns with the file. `0.17.1` did, and both ways were
wrong: Kea sorts the reservations and writes ranges as prefixes, so an equal
one looked different, and a member that was taken out of the file cannot be
told from a default. As long as the file does not change, the pages do not
tell either when Kea was given another configuration than the one in it.

A daemon without a control socket cannot be asked. Its process has to be
younger than the note or the file, and one that was seen with another file
has that one still. The age of a file is that of its last change of any kind
(`ctime`), which is always by the clock of this system: a file can be put in
place with the time it had elsewhere. The price is that a file which was only
given other rights looks changed too. That matters as long as the service has
not seen Kea with this file yet: it is told as not applied then, and Reload
settles it.

What the service knows of the processes is in
`/var/run/luci-app-kea/kea-seen`: their numbers and starts, when the clock was
set, when Kea read its files, and what procd has. An update of the application
starts the service again and leaves Kea alone, so it must not be forgotten
then. After a restart of the system it must: a number and a start could be
those of another process by chance. So it is not with the rest in
`/etc/kea/pair`.

**Never both at once.** A node takes a version only after another one runs it,
and a node whose partner cannot stand in for it does not take one: a reload
would leave the clients without a server. That is a partner that is away,
starting, in maintenance, or in the state `terminated`, in which Kea has ended
high availability, and a server that does not answer on its control socket, so
that nobody knows. The other DHCP server of the node counts as well, but only
when the reload reaches it: procd starts a daemon again when its file is
another one than at the last call of the init script, and leaves the others
alone (measured, by the process numbers). It goes by the bytes: a remark is
enough, although the file says the same to Kea, and the same bytes in a new
file are none. Which bytes procd has is known from the note: the first process
that is started within ten seconds after a reload has those of the note, and
one that was not started again had them already. They stay the same as long as
the process does, since other ones mean another process, so the service
remembers them with it. When somebody else had a process started, procd has
the file of then, or, after a crash, still the one of before; when these
differ, nobody can tell, and the daemon counts as one that would be started
again. The time of the file decides only where there is neither a note nor a
memory. So a DHCPv6 server without a partner does not
stand in the way of a change for DHCPv4, nor of its own end. A restart reaches
them all. A server that is not ready serves nobody and need not wait, and a
passive backup never stands in, so there is nothing to wait for. One case
looks the same and is not: when the change is one of the peers themselves,
such as another port, address or certificate, the servers lose each other
because only one of them has it. Then the node asks the partner's node through
`owsync`, and takes it. A timer is no such change. Another password would be
one, but Kea 3.0.4 stays in touch with a partner that sends a wrong one or
none, seen with its own listener for high availability. That a partner can
stand in does not mean that it answers during a reload. In `hot-standby` the
standby serves no scope until it has taken over, which it does when the
primary stays away. While the primary reads its file nobody answers: four
seconds on a pair of real routers with 24 leases. Clients ask again, and
addresses in use stay valid. What the order prevents is that both are away, or
that the primary does not come back and nobody takes over. A user who applies
a change on a page, or restarts Kea there, is asked instead, with the reason.
The partner may be off for good, and then the remaining router still has to be
managed.

**The state and its merge.** `/etc/config/kea-pair` holds a version of
every item with its time and author, and one section per node with what
that node says about each item. `owsync` carries the file and keeps the
newer of two by their time, which is the wrong one when both nodes wrote.
So a node never takes the file as it is: it merges it with what it
remembers in `/etc/kea/pair/state.json`, which an upgrade of the system
keeps (`/lib/upgrade/keep.d`). Of an item the later version
counts, where a version made on top of another is always later than that
one, whatever the clocks say; of a node, its own latest word. The time of a
version is that of the edit, by the clock of its node and never a time to
come: a file can have any. When the version it was made from has a later
time, because the clock was ahead then, the new one keeps that time and says
its own behind it (`TIME-tEDIT`, in hex). When the clock was ahead twice, by
less the second time, the version it was made from has a time to come behind it
as well, and the new one goes behind that: `TIME-tEDIT1tEDIT2`. It counts as
later than the one it was made from, also on a node with an older release, and
of two such versions the one that was edited later counts. A node with `0.17.4`
puts its time in the place of the first one, so that for the second case both
have to have `0.17.5`. The result
does not depend on order or repetition, so the nodes end up with the same
state. The file is written only when the state changed, and when all is
told, nothing is written. If the private state is lost and the last
reported revision cannot establish a common base, the node keeps its
local edit. Compare both configurations, end the pair and start it on the
node whose copy should prevail.

**Two edits made apart.** The later one counts. The other node sees that
its own version was not the base of the one it takes, and notes that in the
state with the name of the backup: both nodes show it until a user has
read it, and that long the backup is not removed by newer ones. Which edit
is the later one is up to the clocks of the nodes. Kea itself ends high
availability when they differ by more than a minute. An edit made while a
clock was far ahead wins over edits of a node that does not know it, until
that time has come. It has no part in which of two edits counts that were
both made after it. A replaced set of service switches is recorded with its
previous values. Each acknowledgement covers only the messages shown for
each node. At 32 unread conflicts a node waits before replacing another
independent edit.

**Durations** are measured with the time since the start of the system. A
router without a battery gets the time from the network some while after
its start, and a limit measured with the clock was 30 seconds or an hour.
How long a change is under way is measured by each node from the moment it
first saw it, not from the time of its author.

**The first start is a decision.** Two nodes that were set up separately
differ, and no rule knows which one is right. The user picks the node on
its Overview page; the other one joins with nothing of its own. The same
holds when a pair is started again after a stop. A node with a file that
cannot be shared is refused as the source, with the reason: the pair would
have no such file, and would take the one of the partner. A file the source
does not have at all is taken from the partner, or stays what the pair had
before.

**After a boot.** The service starts before Kea. As soon as Kea answers on
its control socket it gets `dhcp-disable` with a time limit, then the
partner is asked, the newer files are taken, and Kea is enabled. The wait is
30 seconds at most, whatever it is spent on: when the partner cannot be
reached, Kea serves with the configuration it has. Within that time the node
also waits for a partner that is just starting with a newer version, and for
ten seconds at most when something that passes keeps it from taking one. If
it then serves with its former file, the log says why. The command is sent
again after each question, which may take two seconds in the first half of
the time, since a reload of Kea, which `ha-cluster` triggers when an
interface comes up, ends it. A gap of up to three seconds is left, in which
a server could answer with its former configuration. High availability takes
two to three seconds itself to get ready after a reload, which covers most
of it. It has an origin of its own, `1999` (Kea counts those of high
availability from 1000), so ending it leaves a `dhcp-disable` of the user or
of high availability in force; without one, as in `0.17.0`, it ended the
user's, and a reload took its time limit away. Each server that is held has
a mark of its own under `/var/run/luci-app-kea`, and whoever comes next lets
it go, also when the other server does not answer: the service, with every
look, or its init script when it is stopped, which tries for ten seconds.

**Sockets.** A socket Kea cannot open is reported. When it could not open
it before the change either, that is a fault of the node, such as an
interface without an address, and does not keep the configuration from the
other one. When the change cost it the socket, the other node does not take
the change, and the node that took it goes back. The messages of Kea are
compared for that, not only whether there are any, and without the numbers
of the sockets. What was lost before is remembered over a restart of the
service.

**What a node goes back to** is the file its Kea ran with, not the one that
was in place. The two differ when a change was saved there and not applied:
to put that one back would apply it, and pass it on. The same goes for a file
of which nobody can tell whether Kea has read it. So the service keeps a
copy of the file whenever it sees Kea run with a new one, as
`/var/run/luci-app-kea/running-*`, which only root can read and which a
restart of the system empties. The change that was only saved is out of its
place then. It is in a backup, and both nodes say so, as with two edits made
apart. Without a copy, as after an update while a change waits, the node does
not take the version, and says that its own change has to be applied first. A
file that is put back is no new change: what the node remembers of it stays
that of before, so it does not win over the version of the partner. The reload
that starts Kea again reaches the other daemons, too. A change of another file
that was saved while the node tried the version, half a minute at most, is
applied by that.

**A daemon that does not run.** Two nodes with the same files are no pair
when one of them does not serve. A daemon that is gone for half a minute,
stopped, or switched off while the other node runs it, is told as a
difference. So is one that was told not to answer clients, when that has
lasted for two minutes: the partner does it for a moment while it fetches
the leases. How high availability is doing is not part of this: the
Overview page has that next to it.

**Blocked on purpose.** A file with includes (the included ones would be
missing on the other node), a file that listens on two addresses of one
network (the mark could not tell them apart), and one from which high
availability was removed (both nodes would serve on their own).

**What a reload costs.** After every load of its configuration Kea looks
for its partner again, and the primary answers nobody for two to three
seconds; measured with a client asking once a second. That is the same as
with Save & Apply before, and is not noticed on the standby. Kea's
`ha-maintenance-start` could move the clients to the partner meanwhile;
`ha-cluster` uses that command for its own maintenance, and two programs
steering one state machine are a greater risk than a repeated question.

**Transport.** `owsync` of `ha-cluster`: encrypted, and already between
the nodes. `/etc/init.d/kea-pair` adds a `sync_group` with `kea-pair` to
`/etc/config/ha-cluster` on every node, since that file is not synced
itself. It does so only where a group passes files on already; it does not
touch a group that lists the file and was switched off, nor an exclusion,
nor a cluster that is switched off or serves DHCP with dnsmasq. This is done
before a pair is started, because a node does not take a file it does not
list itself; until then there is no such file and nothing is passed on.
`ha-cluster` is told to reload only while it runs: a reload starts a cluster
that somebody has stopped.
The service checks the incoming file again immediately before rename. A
concurrent delivery during preparation causes another merge. There is no
shared lock with `owsync`, so a delivery between the last check and
rename can still race. The service bounds each outgoing connection to
five seconds and retries on a later pass. A node with `sync_join` set
waits until its initial transfer completes.

The shared file, the memory and the backups are readable by root only. What
Kea says about a file may quote a secret, also one that was changed since
and that no file has any more. So users with read access get the reasons
without Kea's own words, and not the system log; that needs the permission
that shows the files as they are.

**Side effects of the transport.** From `ha-cluster` 2.0.0-r34 with `owsync`
1.3.0-r9 a node that receives a file tells procd about that file only, and
nothing listens for `kea-pair`. Before, or while an older `owsync` still
runs after an upgrade, it runs `reload_config`. That applies every change
in `/etc/config` that is not applied yet, also one that has nothing to do
with Kea and one that was only typed with `uci set`; what a page of LuCI
saved without applying is not touched. So no such change should be left on
a node of a pair with those versions.

**Taking the application off a node** (`apk del`) leaves the partner with a
last word that says so (tried for ten seconds), takes the shared file out of
every `sync_group` of `/etc/config/ha-cluster` and deletes the pair's two
files, and what the service keeps in `/var/run`. A group that was made for the
file (`managed_by`, or just the name `kea` of `0.17.0`) goes with it, one of
somebody else stays: left in a group, the file would come back from the
partner, with the secrets in it. The files are deleted when the `owsync` that
had the shared one in its list has ended, which takes `procd` a moment after
the reload of `ha-cluster` (at most ten seconds are waited). Until `0.17.4` they
were deleted at once. A session in that moment passed the deletion on, the
partner lost the last word before it had read it, and sent its own copy back.
Three more things could cost the last word, and are looked after: a file of the
partner that was written in the moment before the session, which takes the place
of the one with the last word, the service of this node when it is in the
middle of a look, and would say in the next one that the node is there, and a file
of the partner that is written during the session. `owsync` keeps that one, logs
`Session error: -8` over there and says nothing here: the session ends well on
this side. So a second one follows a second later, for which the file here gets the
oldest of dates. It loses to any other file then, and when it is still here after
that, the partner has the same. A second session at once does not do, since
the partner refuses it while it is at work on the first. That makes a removal one
second longer. A pattern
in the list, such as `kea*`, is somebody's own, and stays. The file does come back
then, and has to be deleted by hand once the pattern is out.
Kea and its files stay. A service that was only stopped says nothing: the
partner notices with the next change, which does not arrive.

**What the partner is trusted with.** Everything: a node that passes files
of `/etc/config` to this one can already change its firewall and its
network. The limits in the decoder are for damage, not for an attack.

**Two versions of the application.** The file has one format, and nodes with
`0.17.0` and a later version keep one configuration. Two things differ until
both have the same version. A replaced edit that was read on a node with a
later version stays listed on the one with `0.17.0`, which knows one time
for all nodes and not one for each. And `0.17.0` accepts more as applied.
Before `0.17.5` a node does not say whether it made a change itself. A
version of its own counts as its change then. When both nodes made the same
one, and the version is that of the node with `0.17.5`, nobody can tell: taking
it back there, where it was only saved, undoes it on the other one as well.
So upgrade both nodes soon after each other, outside of a change that is
under way, and end the pair before going back to a former version.

**Cost.** For a file of 366 KB with 1500 reservations the memory has about
that size, twice while an edit is not yet the pair's, and an edit writes it
a few times on each node. When all is told nothing is written. `rpcd` keeps
what it read for `getPair` for up to ten seconds or until a file changes.

`pair.uc` has the rules and no input or output, `pairing.uc` one node's
step with an environment that tests replace, and `node.uc` the real one.
The tests run two simulated nodes with a transport that prefers either
file at random.

### The firewall rules of the cluster after Kea

`ha-cluster` takes the ports for its firewall rule from the peer URLs in
the Kea files of the enabled daemons. A port changed on the tab would stay
closed until it read them again, so the backend runs
`/etc/init.d/ha-cluster firewall` after `/etc/init.d/kea` was called with
`start`, `restart` or `reload` and succeeded. That is the one place through
which every page makes Kea read its files, and at that moment the file and
the ports Kea listens on agree.

The first plan was `reload`. The reload of `ha-cluster` starts a cluster
that is enabled and not running, and stops a running one that is disabled
in its config: a node whose cluster was stopped for a reason would take its
virtual addresses back because someone saved a DHCP option. The
`ha-cluster` project made the command `firewall` instead. It brings the
rules up to date, reloads the firewall only when one changed, and starts,
stops and signals no daemon, whether the cluster runs or not.

The backend calls it when all of this holds:

- the init script of `ha-cluster` is installed and names the command.
  rc.common answers a command a script does not have with its help text
  and the exit status 0, so an older `ha-cluster` would look as if it had
  done it;
- `enabled` is set in the section `config` of `/etc/config/ha-cluster`;
- `dhcp_backend` is explicitly set to `kea`.

These checks govern the app's direct call to `ha-cluster firewall`.
With the default `auto`, the app skips that call. A running cluster
still updates the rules when Kea serves DHCP. Its `kea.service` trigger
runs `/etc/init.d/ha-cluster kea_changed`, which reloads the cluster.
The trigger leaves a stopped cluster alone.

The backend waits for the command, 15 seconds at most. Two calls at the
same time would write the firewall config together, and rpcd runs one call
after the other. The answer of `setInitAction` has `cluster_firewall`:
true when the command succeeded. The pages add a sentence to their report,
because another package was called than the one the user named; when it
failed they warn, and Kea is still reported as started or reloaded.

Whether a URL changed is not looked at. A call that finds nothing to change
takes a few hundredths of a second, and the enabled daemons, which also
decide the ports, change without any file being written.

### The size of an answer

ubus takes 1 MB in one message. When an answer is larger, `rpcd` ends (tried),
and with it every session of LuCI: everybody has to log in again. So the backend
sends less than that:

- a file of more than 768 KB is not shown, and the page says why, without an empty
  form in its place;
- what Kea says of a file is cut at 32 KB;
- the texts of the changes that wait may have 768 KB together;
- the leases of each protocol are cut at 2000, and both together at 960 KB, half
  of it for each and what one leaves for the other. Those in use go first, then
  the declined and registered ones, each those given out last. They stay in the
  order of their addresses, with only their subnets. `count` and `active` are
  about all of them, and the pages say when there are more;
- of the warnings about a file 50 of each effect are told, and how many more there
  are;
- of the entries of the import those that can be imported go first and those that
  Kea has already last, so that there is room for others after an import;
- of the leases of dnsmasq that Kea did not take, and of the entries that were not
  imported, a page gets 200, and the number of the others. The command `import-dnsmasq`
  lists all of them: `ha-cluster` counts them. A note about hosts with one
  address names five of them. The work is done by the time the answer is made, so a
  page that does not get it could only say that it does not know.

`answer.uc` works out how large the message is that `rpcd` makes of an answer, and
looks at each of them last. One that is too large all the same is not sent, and
the page says that no answer came, or for a change that it is carried out.

### Where the log goes

The Global settings tab has one field for the output of the loggers. It
shows what the file has: one output, several different ones, or none, in
which case Kea prints to its standard output. It offers two outputs to
change to, the system log and the standard output, both of which end in the
system log on OpenWrt. A log file cannot be chosen there: Kea writes log
files only to `/var/log/kea`, which OpenWrt does not create, and a file
elsewhere stops the daemon. A file that is already configured stays until
the field is changed, and can still be set on the Configuration page.

Choosing an output sets it in every output option of every logger. Options
that only matter for a file (`maxsize`, `maxver`, `flush`) stay; Kea accepts
them with syslog. Without any logger the form adds one for the daemon.

### Setting Kea up from dnsmasq

A router that moves from dnsmasq to Kea, by hand or because `ha-cluster`
switches a cluster, needs a Kea configuration that serves what dnsmasq
served. On the test router of the owner, a configuration made by hand in
the forms listened on no interface and had a subnet without a pool, and
`ha-cluster` refused to switch four times. `setup.uc` makes one instead,
and both the command `setup-from-dnsmasq` and the Setup page use it.

What it reads: the pools of `/etc/config/dhcp` (or, with `ha-cluster`,
the interfaces it names as the DHCP interfaces of the cluster, with their
device and virtual addresses), the static IPv4 address of each interface
in `/etc/config/network`, and the domain of dnsmasq. What it makes, for
each interface: a subnet bound to the device, the device with the
router's own address in the list Kea listens on (named alone, the device
makes Kea open a socket for each of its IPv4 addresses, the virtual ones
of a cluster too, and take each request once per address), the pool as
dnsmasq counts
it (start and limit from the network address, ending before the
broadcast address), the lease time with renewal at a half and rebinding
at seven eighths of it, and the options. The options of the pool that
have a Kea counterpart are taken over (router, DNS, domain, domain
search, NTP, NetBIOS), 0.0.0.0 standing for the router itself as in
dnsmasq; without them the clients get the router as gateway and DNS, the
virtual address of a cluster where there is one. Tagged and vendor
options and other numbers are listed as not carried over. With a cluster
whose nodes have their Kea roles, a pair in hot standby is added, with
the timers of the bench of the `ha-cluster` project; with
`kea-hook-run-script` and `kea-dnsmasq-hosts` the hook for client names
in DNS. The daemon logs to syslog at INFO, except for the logger
`kea-dhcp4.commands`, which logs at WARN: Kea logs every command it
receives at INFO, and in a pair that is a heartbeat of the partner every
three seconds plus each `status-get` of `ha-cluster`, which filled the
system log of the owner's routers with 340,000 lines a week. Checked with
Kea 3.0.4: the commands' INFO messages are gone, their errors still reach
the system log, and the form's field for the log output moves both
loggers.

It writes a file that is missing or still the example the Kea package
installed: owned by the package in the database of apk, and not marked as
changed by `apk audit --backup /etc/kea`. When `apk audit` fails it prints
nothing, so its exit code is checked: a failure counts as a changed file. A file someone has changed is
never replaced by the command, which `ha-cluster` runs on its own. The
page shows what it would write, so that the change can be made by hand,
and replaces the file only when the user asks for it and confirms that
what the file holds beyond dnsmasq's settings goes; the file is kept as a
backup. That is the owner's decision. Writing goes
through the save of the pages: Kea checks the text with its hooks, the
example is kept as a backup, and the lock is held.

The command does not ask `ha-cluster` from inside rpcd. `ha-cluster`
passes its reply with `--cluster -`; without it the command asks over
ubus itself, which is safe outside rpcd. The page fetches the reply in
the browser and passes it to the backend. rpcd, which answers for
`ha-cluster`, reloads for a moment when a package is installed, as the
bench of the `ha-cluster` project showed: both ask a second time after a
pause, and while an installed `ha-cluster` still does not answer they
write nothing, since the result would lack the pair.

The leases dnsmasq has given out are handed to a running kea-dhcp4 with
lease4-add, after it was started on the new file: each lease that has
not run out and lies in a subnet of Kea. Kea refuses an address it has
leased already, so a second run, or a run on both nodes of a pair, adds
nothing twice. dnsmasq 2.93 kept its lease file when it was restarted
without any DHCPv4 range (measured); a caller that wants to be sure can
save a copy before and pass it with `--leases-file`. The lease file is
read only when it is a plain file of root's own, no link, of at most
4 MiB: it lies in `/tmp`, where a pipe in its place would block rpcd. The
init script of dnsmasq creates it as root, and in `/tmp` a file of root's
can be replaced by root alone, so it cannot become a pipe between the
check and the read.

### Who may see and do what

The ACL of the application has two groups. An external audit of `0.11.0`
and `0.13.0` showed what that split did not cover; since `0.14.0`:

- A reader gets the configuration files without their passwords and secrets:
  the values of all members with `password` or `secret` in the name, in
  letters of any size, and the password in a URL are replaced by eight stars.
  Only a name that ends in `-file` is a path, and its value is shown. A name may
  be written with escapes (`"\u0070assword"`), and a comment or an include
  directive may stand between a name and its value. Where a directive stands
  there, the value is hidden whatever the name is: the file may have another
  name in it.
- Kea puts an included file in the place of its directive sign by sign, so one
  with `], "password": [` in it makes a password of what stands behind the
  directive, and Kea takes that (measured with 3.0.4). So the text is read as
  Kea reads it, with the contents of every file it includes, eleven files deep
  as Kea goes. A reader sees nothing of a text when a secret begins in one file
  and ends in another one, when a file includes itself, or when there are more
  than 1000 files or one of more than 8 MB.
- In a string everything from the colon behind the first user to the last `@` is
  the password of a URL: quotes, blanks, line breaks, slashes, another `@` and
  another URL. It is none when only digits stand between the colon and a slash,
  which make a port, nor behind an address of IPv6 in brackets with a port, a
  slash or nothing after it. So a text with a URL and an address of mail behind
  it loses more than it has to. Nobody can tell the two apart, and a rule that
  tried ended at the wrong `@` twice.
- An included file of more than 4 KB that names no secret, such as a list of
  reservations, is taken as one value, since its tokens alone take a second or
  more. That does not go for one that stands where a secret does, or the name
  of the file of a key: what is in it is the secret then.
- What stands in a comment is anything, such as the password of before, with
  or without quotes, on the line behind it or five lines below. Until
  `0.17.4` rules told which word of a comment is a secret. Three releases
  made them longer, and each audit found another form that they showed. Since
  `0.17.5` there is one rule: when a file has a secret, every comment in it is
  shown as `[hidden]`, one for one, so that each line keeps its number. A file
  that never mentions a password or a secret is shown as it is.
- When a file with a secret is not in order, because a quote is missing for
  example, nobody can tell where its values begin and end. A reader sees
  nothing of it but the place of the error. Kea does not run with such a
  file, and only who may change it can put it right. What Kea takes beyond
  JSON is no error: an include directive, several commas in a row, a number
  like `.5`. A file with lists more than 30 deep is withheld as well, since
  the JSON reader of ucode ends there.
- Kea quotes a secret in what it says of a file, whole or in part: the piece of a
  TSIG key between two colons, what stands in front of a slash in a URL, the
  first word of the file of a key, or the rest of a line with a quote missing.
  Up to `0.17.4`, and in the drafts of `0.17.5`, the code knew the secrets and
  took their parts out of the message. Each review found one more part. So
  nothing is guessed any more: a reader gets the text of Kea only for a file
  that is in order with all it includes and has no secret, no password in a URL
  and no file with a key, or that never mentions a password or a secret at all.
  Of any other file there is the place of the error (`error at 27.5 [hidden]`),
  with "in an included file" when it is not in the file itself, and nothing for
  one that Kea takes. The file and those it includes also have to be the same
  after the check as they were before it. What the application says itself, such
  as that Kea is not installed, is told as it is.
- The log is for users who may read the raw files as well. Its secrets are masked
  so that they do not get into a picture of the page, and not to keep them from
  anybody. What has fewer than four signs stays, or it would go out of every
  line.
- A search with a regular expression ends at a NUL byte, and Kea takes
  `\u0000` in a string. So another control character takes its place in these
  searches. It was a blank at first, and a blank ends a URL.
- The ucode of OpenWrt 25.12.7 takes `^`, `$`, `.` and `[^x]` in an expression
  for each line of a text, and that of 25.12.6 for the text as a whole. So a
  value with line breaks was taken for `true` or `null` there, and shown, when
  one of its lines was. The code uses none of these for a text that may have
  more than one line: `expr.uc` has the functions for it, and the tests run with
  both.
- A string of a file gets into other answers as well: the identifier of a reservation
  into the notes of the import, the name of a server into the state of the pair and of
  high availability, the interface of a subnet or the reserved name of a client into
  the list of leases. Kea takes a URL for most of these. Up to `0.17.4` each place
  had to think of that, and six did not. Now every string of the answer to a method for
  readers goes through one function (`config.for_reader`) as the last thing before it is
  sent, by a list of these methods, and a test compares that list with the ACL.
  `getConfig` and `validate` are not on it: they have whole texts, and mask them
  themselves. A string with a quote in it that tells of a password or a secret is
  hidden as a whole. It is a piece of a file that Kea refuses, where the JSON reader of
  ucode sees one string.
- The name of a file in an include directive may be a URL with a password, and is
  masked like one in a string, also when it is written with escapes. Kea knows none
  there, but who reads the text does. Kea names the file when it cannot open it.
- What a value says in plain words is shown, as in the member `comment` or a
  description in `user-context`: that is data of the server, and nothing marks
  a password in it.
- The pages that edit a file ask for it with the write-level `getConfigRaw`
  first and fall back to the other one. A text with a masked secret or a
  hidden comment is not saved, so what a reader saw and passed on cannot
  replace the real file. A node of a pair that goes back to its former file
  does not ask that: the file was there before.
- The `secret-file` of a TSIG key has to be directly in `/etc/kea`, unless the
  file on the router names it already. `kea-dhcp-ddns` reads it as root and
  quotes its first word when that is no key, so any file could be asked for. The
  file with the API password is there as well, and is refused. A
  backup may go back with another one, since it was the file of this router, and
  so may the version of the other node of a pair, where the same was looked at
  when it was saved.
- Kea checks a file as root, and its errors quote what it read. An include
  directive would let a writer have Kea read any file of the router, and
  the run_script hook looks at the path it is given before it checks the
  directory. So a text may include only a `*.json` or `*.conf` file
  directly in `/etc/kea`, which is no link, and may name only a script in
  `/usr/share/kea/scripts`; both are refused before Kea sees the text.
  Kea's lexer allows blanks and line ends inside a directive
  (`<? include "x" ?>`), so every `<?` of a text is checked as one, also
  within a string or a comment. That refuses a text with a `<?` that Kea
  would not take for a directive; a string can write it `\u003c?`. It is
  kept so, because any difference between this check and Kea's lexer in
  telling strings and comments apart would open the hole again. In a text
  with an include, which is not JSON, the run_script hook is looked for
  with escapes decoded, and the path of a library is trimmed as Kea trims
  it.
- `validate`, a read-level method, checks only the files on disk.
- What is left open: a user who may change the files can learn whether a file
  exists anywhere on the router, but not what is in it. Kea opens the paths of
  several settings as root when it checks a text, such as `password-file` or
  the certificates of a control socket, and says of one that is not there
  something else than of one that is no good. Such a user runs Kea with a
  configuration of their own anyway, and names its files.
- A writer may change the Kea files and run Kea; it may not stop the DNS
  of the router. dnsmasq and odhcpd are therefore no longer stopped or
  disabled from here. Their DHCP is switched off per interface in
  `/etc/config/dhcp`, through LuCI's own page and its ACL.
- Whatever comes from the router is shown as text. LuCI's `E()` puts a
  string child into `innerHTML`; the pages give it a list, or for LuCI's
  table helper a value escaped with `%h`. `test/js/children.test.js`
  refuses a child that builds or picks a string outside a list. A text
  area gets its text as its value: as a child, its entities would be
  decoded.
- A host name goes into a reservation only when it is one (letters,
  digits, `-` and `_`, joined by dots): Kea hands it to the clients and to
  DNS as it is written, and a name in a lease may come from another server
  of a pair, which passes on what it is sent.

Not done yet: authentication of the high availability peers (Kea's
basic-auth or TLS), which the same audit asks for (CA-HACLUSTER-01). It
needs a secret shared by the nodes, which `ha-cluster` is to provide.

### Client names in DNS

dnsmasq answers for the names of the clients it serves, from its own
leases. Under Kea that is gone: dnsmasq takes no DDNS, and OpenWrt has no
package that gives the leases of Kea to it. The `ha-cluster` project made
two packages for it: `kea-hook-run-script`, the run_script hook of Kea,
which runs a script for every lease event, and [`kea-dnsmasq-hosts`](https://github.com/woffko/openwrt-ha-feed/blob/master/kea-dnsmasq-hosts/README.md), whose
script only notes that something changed and whose service then writes a
hosts file for dnsmasq from the lease files of Kea, and has dnsmasq read
it. In a pair of Kea servers the leases are on both nodes, so each node
writes its own file.

This application only writes the one hook entry, by a switch on the
Global settings tab of each DHCP page:

```json
{ "library": "/usr/lib/kea/hooks/libdhcp_run_script.so",
  "parameters": { "name": "/usr/share/kea/scripts/kea-dnsmasq-hosts", "sync": false } }
```

Kea 3 runs scripts from `/usr/share/kea/scripts` only; with another path
the hook does not load and the check refuses the file. With `sync` false
Kea does not wait for the script, which in Kea 3.0.4 it does not anyway.

The switch is shown when the library and the script are installed, and
also when the file has the entry without them: Kea would not start with
it, and the switch is the way to take it out. An entry of the hook with
another script is left alone, and the tab says so instead of showing the
switch. Kea loads hooks when it starts, so the change takes effect with
Save & Apply, which restarts Kea for a changed file.

### Leases on the status overview

LuCI shows the leases of dnsmasq and odhcpd on its status overview, under
"DHCP Leases". With Kea serving, that section is empty, and the leases are
where nobody looks for them. So the application adds a section of its own
to that page, `view/status/include/41_kea.js`, which the page loads with
its other sections and reloads every few seconds, and shows the same on
its Overview page, limited to the ten leases given out last of each
protocol.

The tables follow those of LuCI: interface, hostname (with the name the
network knows for the MAC address, when it differs), address, MAC address
or DUID and IAID, remaining time, and a button "Reserve IP". The interface
is the one of the Kea subnet the lease is in; a relayed subnet has none.
A declined address is not shown there: it is nobody's lease.

"Reserve IP" turns the lease into a reservation in Kea. LuCI's button for
dnsmasq writes a static lease to UCI and lets the user apply it; here the
reservation goes into the Kea file at once, after a dialog that shows it
and lets the user change the hostname, and a running Kea is made to read
the file. The backend builds a static lease of the address and the MAC
address or DUID and passes it through the import, so the same checks apply
(a Kea subnet must hold the address; neither the client nor the address
may be reserved already; Kea must accept the file), under the same lock.
The button is greyed out when Kea already reserves an address for the
client or the address for another client, also in a disabled reservation,
and for a delegated prefix, which the import does not reserve.

### The import from a shell

Another package that switches a router from dnsmasq to Kea, as
`ha-cluster` does with its backend `auto`, has to import the static leases
first and without anyone at the page. It could call `importDnsmasqCommit`
over ubus, but not from anything the backend of this application runs and
waits for, such as the command `firewall` of `ha-cluster`: rpcd would wait
for itself, as it did for the nodes of a cluster. And rpcd has to run.

`/usr/libexec/luci-app-kea/import-dnsmasq` uses the library directly
instead. Without arguments it imports what the Import page selects by
itself, the entries that are ready. `--include-review` adds those that
lose a setting or are disabled. An entry that would change a reservation
Kea already has is never imported here: that needs someone to look.

It reports, as JSON, what it imported and what it left (by status, and
each left entry with its key, name, identifier and the reason), as the
files are after the run, so that the caller can name what it could not
carry over. The exit status says whether anything was refused: 0 also when
there was nothing to do, so that a caller can run it at every switch.

### The lock

Since the import command there are two writers of the Kea files: rpcd,
which runs one call at a time, and that command. Both read a file, change
it, check it with the Kea binary and rename a temporary file into place,
under the same name. Every change therefore runs under an exclusive lock
on `/var/run/luci-app-kea/config.lock`: a save, a restore, and an import
from reading the files to writing the last one. The lock is the kernel's
(`flock`), so it goes with a process that dies; a holder waits up to ten
seconds for another one, then gives up and writes nothing. Its directory
is made for root alone and nothing is locked when it is not such a
directory: in `/var/lock`, where it was before `0.15.2` and anyone can
write, another user could take the lock first or put a pipe in its place.

It does not cover a page that loaded a file before an import and saves it
afterwards. Since `0.17.0` a page sends back the revision of the file it
was filled from (time, size, inode and SHA-256 digest), and the save is refused when the
file has another one: the form keeps what was typed, and Reset loads the
present file.

### Telling other packages about Kea

After the application runs `/etc/init.d/kea` with `start`, `restart`,
`reload` or `stop`, it sends the procd event `kea.service`, with the action
as `data.action`. A package that wants to know registers a trigger, as
`ha-cluster` does with
`procd_add_raw_trigger "kea.service" 1000 /etc/init.d/ha-cluster kea_changed`.
procd runs that command on its own, after the delay, so nothing of it
happens inside the call of the application, which returns at once. The
event is sent whether the script succeeded or not: it says that something
was done, and a listener looks at Kea itself.

There is no event when a component is switched on or off on the Services
page. That only changes `/etc/config/kea`; Kea is not started until the
user does so, and a listener that acted on the flag would switch dnsmasq
off before Kea answers.

### Second DHCP server on an interface

The backend reports for each OpenWrt interface whether `/etc/config/dhcp`
makes dnsmasq or odhcpd serve DHCPv4 or DHCPv6 on it. The editor warns on the
tab of such an interface while Kea is enabled on it and dnsmasq or odhcpd is
running. It is a warning, not a block: moving a network from dnsmasq to Kea
passes through this state.

The same reading of `/etc/config/dhcp` is shown on the Services page, by
service: the interfaces on which dnsmasq answers DHCPv4, those on which
odhcpd answers DHCPv6 and sends router advertisements, and whether dnsmasq
is a DNS server. The rules are the ones of the init scripts of OpenWrt
25.12: a section with `ignore` serves nothing; dnsmasq answers DHCPv4 unless
the section says `dhcpv4 'disabled'`; where odhcpd is the main DHCP server
(`maindhcp`) it answers DHCPv4 instead, on sections with `dhcpv4 'server'`;
DHCPv6 and router advertisements need `server`, `relay` or `hybrid`; dnsmasq
is a DNS server unless its port is 0.

The way to hand a network to Kea is to switch DHCP off for its interface,
not to stop a service: dnsmasq is usually the DNS server as well, and odhcpd
sends the router advertisements. The page says so, and asks before it stops
either of them, or takes it out of the boot sequence, while it has such a
duty.

## Test plan

### Importer

Covered by `test/ucode/importer.uc` and `test/ucode/target/import.uc`:

- a dual-stack section yields two reservations;
- every "Cannot import" reason above;
- settings that are not carried over;
- a reservation Kea already has, a changed address, a changed hostname;
- duplicates among the static leases;
- token placement with one and with several DHCPv6 subnets;
- import of a selection, of a disabled lease, of an update;
- a second import changes nothing;
- if Kea rejects one file, neither is replaced;
- the import command: its arguments, a dry run, a run and a second run,
  what it leaves, a refusal, and no Kea configuration; on the target, the
  installed command and its exit status.

### Backend RPC, with temporary config roots

- read status; read and write service config;
- backup creation; rollback from backup;
- config validation success and failure;
- import dry run and import commit.

### Browser

Playwright against a real OpenWrt target. Done: no JavaScript errors on any
page; the editors, the high availability tab, the raw editor, the backups
and the import end to end, including a refused wrong value and invalid JSON.
Still to do:

- overview renders package and service state;
- services page toggles components.
