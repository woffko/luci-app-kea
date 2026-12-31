# Changelog

What changed for users of the package, by package version
(`PKG_VERSION`-`PKG_RELEASE`). The version rules are in
[docs/RELEASING.md](docs/RELEASING.md); the development log, with the
reasons behind the changes, is in [docs/HISTORY.md](docs/HISTORY.md).

Released versions are tagged `vX.Y.Z` and have their package on the
[Releases page](https://github.com/woffko/luci-app-kea/releases). All
versions are alpha.

## 0.17.6-r1 (2026-12-31)

### Fixed

- With [luci-rs](https://github.com/woffko/luci-rs) in place of LuCI's own web
  interface, almost every page said that a call was blocked. Every page asked
  whether a change of Kea waits, also those of other applications, which may not
  ask that there. They do not ask any more. The pages of Kea have the note
  **Unsaved Changes: Kea** above their content there, where it was missing
  though the messages of the pages point to it. In LuCI nothing changes.
- With luci-rs a user who may only read sees the configuration files, as in LuCI.
  The pages said that the router gave no answer: a refused call has another
  number there, and they did not know it.
- With luci-rs a call that takes longer than luci-rs waits, 15 seconds, is told as one
  that may still be carried out, and not as "Nothing was changed".

### Upgrade notes

- With luci-rs, after an update from `0.17.4` or older, run
  `/etc/init.d/luci-rs-broker reload` once, or restart the router. luci-rs does not
  notice by itself that the list of calls the pages may make has grown.

## 0.17.5-r1 (2026-12-31)

### Added

- What is saved and not applied yet is shown at the top of every LuCI page, as
  **Unsaved Changes: Kea**, as LuCI does for its own changes. A click shows the
  changed lines, and applies them or takes them back. The same goes for a
  daemon that was switched on or off. After the update, log in to LuCI again, or
  open it in a new tab, to see it on every page: LuCI looks for such additions
  once per login.

### Fixed

- **Save & Apply** did nothing when the change had been saved before: it said
  that there were no changes to save, and Kea went on with the former
  configuration until somebody reloaded it. It applies such a change now, on
  the DHCPv4, DHCPv6, Configuration and Services pages.
- **Save & Apply** for one daemon could stop another one, whose saved file has a
  setting that Kea does not start with, and the page told only that the first
  one was applied. It asks before now, as do **Reload** and **Restart** on the
  Services page. They ask as well when Kea refuses the file of a daemon that runs,
  such as one that was changed by hand, and find such a setting also in a file with
  an include directive.
- A double click on **Save & Apply** told that nothing was saved, next to the
  message that the change was saved and applied.
- What was typed on a page while **Save & Apply** was still at work was gone when
  the page showed the saved file. The page takes no input until it is done.
- In a pair, a change that was applied, changed once more within a few seconds
  and then put back could stay "not applied", and did not get to the partner.
  After a second click on Apply the later change could even be applied on both
  nodes, though nobody had asked for that.
- When the router did not send the configuration in time, the DHCPv4 and DHCPv6
  pages showed the form of an empty file, and **Save** replaced the whole
  configuration by what stood in it. The page says now that the file did not
  arrive, and shows no form.
- **Save & Apply** said that the configuration was applied, and Kea went on with
  another one, when somebody had given it that by hand and the file was then
  the one it had been started with. Kea is started again now. On a router of a
  pair whose partner cannot stand in the page asks first, and says that the
  change waits when the answer is no. The service of the pair could have Kea read
  its file without a question then, and the only server gave no addresses for a
  minute. It does not any more.
- **Start** on the Services page started a DHCP server again that was running,
  when a change of its file was saved and not applied. It asks now what **Reload**
  asks: when the partner of the pair cannot stand in, and when Kea does not start
  with the file.
- A file of more than about 47 KB, or some 400 reservations, cannot be saved from
  the pages, because the web server takes 64 KB at once. The page said nothing
  about it, and says now what the reason is.
- In a pair, a change of the control agent or the DDNS daemon stayed "not
  applied" when Apply was pressed twice at once.
- When the router took more than 20 seconds to save or to reload, the page said
  nothing at all, and when it did not tell in time what runs, the page said that
  the service was stopped. It says now that no answer came, and that the router
  may have done it all the same.
- A user who may only read could see a part of a password or a key in what Kea says
  of a file with an error, such as the piece behind a colon. Such a user gets only
  the place of the error now when the file has a password or a secret. A password
  in a URL was also shown when a line broke inside of it, and in the name of a
  lease database.
- A user who may only read could see a former password in a comment when a
  colon followed it, as in `// was "...": changed in May`. Such a user sees no
  comment at all now in a file that has a password or a secret, and nothing of
  such a file while it is not in order. Such a user could also see the secret
  of a file that Kea includes from another directory, when Kea refused it, the
  end of a password with an `@` in a URL, a password with a quote or a slash in
  a URL, a value behind a name with `\u0000` in it, and one with an include
  directive between the name and the value. The same goes for the key in the
  `secret-file` of `kea-dhcp-ddns` when it is not valid, for a secret that is
  all there is in an included file of more than 4 KB when Kea refused it, and for
  the comments of a file when only one that it includes has a password in a URL.
- A user who may change the configuration could have the first word of any file
  of the router shown, by naming it as `secret-file`. Only a file in `/etc/kea`
  can be named from the pages now, or one that the configuration names already,
  and the one with Kea's API password cannot.
- The value of every member with "password" or "secret" anywhere in its name is
  masked for such a user, unless the name ends in `-file`. It was only for names
  that end in one of the two words.
- On OpenWrt 25.12.7 such a user could see a password with a line break in a URL,
  and a list or an object of passwords with `true`, `false` or `null` alone in
  one of its lines: the ucode of that version reads regular expressions line by
  line.
- The page said that an address was not reserved, or that a file could not be
  saved, when it only got no answer in time, and told a user without the
  permission for something that the router gave no answer.
- When the router met an error on its way, or could not send its answer, the page said
  that saving, reloading, importing or moving leases had failed, although it was done or
  partly done. It tells now what was carried out, what may be, and what was surely not.
  When a file was saved and could not be applied, it says both.
- After a save without an answer in time the next one was refused as if somebody else
  had changed the file, when it was the page itself. And an edit that was undone after
  such a save was told as no change, while the file had it.
- An import of thousands of entries at once is more than the web server takes. The page
  says so now, and sends nothing. When the DHCPv6 file could not be written after the
  DHCPv4 one, it names the one that was.
- A user who may only read could see the password in a URL that stands for a name or an
  identifier in the Kea files: in the preview of the import, in the list of leases, in the state
  of a pair and in the name of a file to be included.
- Without an answer in time the Overview page said "No" to everything, Services
  "Missing" and "Stopped", Leases that there are none, and the forms that packages
  are not installed. They say now that no answer came.
- A configuration file of more than about 1 MB, or thousands of leases, subnets or
  static leases, ended `rpcd`, and with it every login to LuCI. Such a file is not
  shown now, and the page says why. A list that is too long is cut, and the page
  says so. Of the leases those in use and given out last stay.
- With a few thousand leases the pages that show them held up the router for many
  seconds. It takes about a tenth of the time now.
- A lease in a shared network was not marked as reserved, and **Reserve IP** said
  that its address is in no subnet.
- The log on the Overview page was unreadable or empty when a password was very
  short or a common word, such as `kea`.
- A Kea that somebody stopped while the page asked a question was started again
  by the answer yes.
- Services said "completed" after a start, a reload or a restart although a daemon
  had ended right after it because of its configuration. It names that daemon now.
- Switches on the Services page that were set back to what Kea runs with restarted
  it all the same.
- The raw editor said "Loading..." for ever when its first file could not be read.
  It starts with the first file that exists now, and tells the reason.
- The Overview page said that the user may not read the log when the router gave no
  answer, and the raw editor that there are no backups.
- When the raw editor could not load a file again after a save, the next save was
  refused as if somebody else had changed the file. Its list could also name
  another file than the one in the editor.
- A file with a row of eight stars in a comment could not be saved when the
  word "password" stood in quotes above it.
- A node of a pair could refuse to go back to its own former file for the same
  reason, when Kea did not come up with a version of the partner, and stayed
  without a DHCP server.
- In a pair, a change that was only saved could count as applied, and get to the
  partner, when the clock of the router was set for a moment and set back while
  it was saved.
- Of two changes made while the routers did not reach each other, the earlier
  one could count when a clock had been ahead twice before.
- Taking the application off a router of a pair could go unnoticed on the other
  one, and leave the shared file with the configuration behind, when the two
  passed files to each other at that very moment, or when the other one changed its
  file just then. It takes a second longer now.
- Showing or saving a file with thousands of reservations and a secret takes as
  long as with 0.17.3 again, about half of the time 0.17.4 needed. The Overview
  page needs a fifth of it.

## 0.17.4-r1 (2026-12-28)

A third round of the independent reviews, on 0.17.3.

### Fixed

- In a pair, a change saved within about a second after another one was
  applied could be applied along with it on both routers, although nobody
  had asked for that. On a router where Kea takes several seconds to start,
  that time was longer. There Kea itself may still start with the later
  change, but it is told as not applied, and does not get to the partner.
- A change that was saved and not applied could be applied along with
  another one from the other router: when both had saved a change of the same
  file, when Kea did not answer at that moment, or when its service was off
  on the other router. It could also count as applied after the clock of the
  router was set back, be it by a few seconds, or when another program gave
  Kea a configuration of its own over the control socket meanwhile, also one
  with the same value in another subnet or with a part of the change in it.
- A change that was applied could stay "not applied", also after a restart of
  Kea, when its file had the time of another system, as after `scp -p`, when
  the clock of the router had been set several times, or when a change from
  the other router came in at the same moment.
- Of two changes made while the routers did not reach each other the earlier
  one could count, when the file or a clock had been ahead before.
- A comment that ends with two stars, `/** like this **/`, made all up to the
  end of the next comment invisible to the pages and to the pair, although
  Kea read it. In a pair, the other router got its file without it.
- A node that goes back, because its server does not come up with a change of
  the partner, went back to a change that was saved there and not applied, and
  applied it. It now goes back to what Kea ran with. The change that was only
  saved is in a backup, and the pages name it.
- A node that went back could also bring an older change of its own to both
  routers, over the later one of the partner.
- A DHCPv6, DDNS or control agent service that was enabled or disabled on
  the Services page, and not started or stopped yet, was already started or
  stopped on the other router. It now waits for Save & Apply, and the pages
  say so. A change from the other router no longer applies it along.
- Save & Apply did not ask, although the partner could not stand in, when
  only a comment of the file had changed. Kea starts again for that too. It
  no longer asks when the file was written again with the same content, or
  got other rights, or when the clock was set back.
- Users with read access only could see a secret in a configuration file
  when its quotes were missing and its name was written with escapes, or
  stood below a comment, or when a quote was missing elsewhere in the file.
  A comment with quotes in it, between a name and its value, could also make
  them see a valid file wrongly, or one of its passwords. The same goes for a
  password in a line that is commented out, whatever comments and signs are
  around it. What is in quotes in a comment next to a secret or below it, or
  behind the word "password", is hidden as well, since it is often the
  password of before. A file with a very long line took very long
  to be shown.
- A node whose address is in none of the peer URLs, as when the servers meet
  over a tunnel, could take its own earlier message for one of its partner.
  It then kept a configuration with which its server did not find the
  partner.
- What the pages advise to a node that does not know its name did not help
  after a router was replaced. They now name what does: an address of the
  node in the peer URL of its server.

## 0.17.3-r1 (2026-12-25)

### Fixed

- After an update from 0.17.1 or before, a node of a pair said that a change
  is not applied until the next change or Reload, when Kea had last read its
  file under 0.17.0. Kea ran with the right file, and changes got through
  all the same. The service now has Kea read the file once more, when the
  partner can stand in.

## 0.17.2-r1 (2026-12-25)

A second round of the two independent reviews, on 0.17.1.

### Fixed

- A change could count as applied that Kea had not read, when Kea was
  reloaded from elsewhere in the second of the save, or when Kea has no
  control socket. The other way round, a change that makes no difference to
  Kea, such as another order of the reservations, stayed "not applied" for
  ever, also after Reload.
- A pair with DHCPv4 and DHCPv6 got stuck when `kea-dhcp6` was switched off,
  or when both servers got other ports for high availability: each server
  kept the other one from its new file.
- A node went on with a configuration with which its server never found the
  partner again, and served nobody.
- After a boot the DHCP servers could be held for longer than 30 seconds.
- A clock that was set back while a node tried a new configuration made it
  go back to the former one.
- Users with read access only could see a secret in a configuration file
  when its quotes were missing.
- A node with the default host name and a file copied from its partner could
  go by the name of the partner. A node that does not know its name now says
  so instead of keeping silent.
- Removing the package deletes only its own sync group of `ha-cluster`, not
  one of yours that is called `kea2`.
- A socket that a new configuration costs a node is not excused by another
  one that was closed before.
- After a rollback that failed the other files of that node were shown as
  not taken over. A server that was told not to answer clients was a fault
  at once instead of after two minutes. A virtual address that is switched
  off in `ha-cluster` was not taken for one of the node.

### Changed

- Restart, and Save & Apply on the Services page, ask as well where the
  partner cannot stand in. A reload that changes nothing for a server no
  longer asks.
- When a file is written and Kea reloaded from elsewhere in the same
  second, as by a script, the service has Kea read the file once more to be
  sure.
- Users with read access only no longer see buttons for the pair, which did
  not work for them.

## 0.17.1-r1 (2026-12-25)

Two independent reviews of the pair in 0.17.0 found cases in which it said
to be identical and was not, or in which a node could stay without DHCP.

### Fixed

- A change that was saved and not applied could reach the partner while
  this node went on with the former configuration, with both nodes calling
  the pair identical. That took a reload in the same second, or a clock
  that was set back.
- The pair stayed green when Kea lost a socket later, was told not to
  answer clients, or was not installed on one node.
- After a boot, a DHCP server could stay switched off when the other one
  (DHCPv4 or DHCPv6) did not answer, and a `dhcp-disable` of the user was
  ended.
- A node that was switched off could serve for some seconds with its former
  configuration, when the partner had begun with a new one just then.
- A node could reload the only server that was answering clients: after a
  change of a timer of high availability while its partner was in
  maintenance, when the partner's state was not known, or for the sake of
  the other DHCP server.
- Going back to the former file survives a loss of power at any point, does
  not overwrite a file that was corrected by hand meanwhile, and also
  happens when a server hangs in its start. The backup it needs can no
  longer be the one that is deleted when the clock is behind.
- A node that lost its memory of the pair, its addresses for a moment, or
  whose file was copied from the partner no longer passes on an old file or
  goes by the name of the partner.
- Up to 32 replaced changes stay listed until you have read them, and only
  those you saw are put away. For the switches of the daemons the former
  settings are shown.
- A password in a URL, or one written without quotes, is masked where Kea
  quotes it.
- After an update or a removal of the package the former service ends
  instead of going on. Removing it takes the shared file out of every group
  of `ha-cluster`, so it does not come back from the partner, which is told
  also when the transport is busy at first.
- The service and the pages take about a fifth of the time with a large
  configuration (1500 reservations).

### Changed

- Where the partner cannot stand in, Save & Apply and Reload ask before
  Kea reads its files: clients get no answer meanwhile.
- The Kea log on the Overview page and Kea's own words about a problem of
  the pair need the write permission of this application. They can quote a
  secret, also a former one.

## 0.17.0-r1 (2026-12-23)

The two routers of a high availability pair exchanged their leases and had
their configuration made twice: a reservation added on one was missing when
the other took over.

### Added

- One Kea configuration for the nodes of a pair, on routers with
  `ha-cluster`. On the Overview page of the node whose configuration is
  right, **Use the configuration of this node for both** makes it the one
  of the pair. Then a change applied on either node changes both: subnets,
  pools, options, reservations, hooks, loggers, and which daemons are
  switched on. Each node puts in its own server name and addresses, has its
  own Kea check the file, keeps a backup, and takes it only while the other
  one serves; if its Kea does not come up, or the two servers lose each
  other, it goes back and says so. **End the pair** on the same page lets
  each node keep its own configuration again.
- The pages say whether the pair is identical, that a change is on its way,
  or in red that the pair is not identical, with the node, the file and the
  reason. That includes a daemon that is stopped or switched off on one node,
  a node in maintenance, and a node the application was removed from.
- A node that was switched off asks its partner for the present
  configuration before it answers clients, for half a minute at most.
- When both nodes were changed while they could not reach each other, the
  later change counts. The page names the other one and its backup.
- `/usr/libexec/luci-app-kea/pair start|stop|retry|status` for scripts.

### Changed

- A page no longer undoes a change that was written while it was open, by
  the other node, another page or a program: the save is refused with that
  reason, and what you typed stays in the form.
- Reading a Kea file without comments is much faster (2 ms instead of 157
  for one of 59 KB).

## 0.16.0-r1 (2026-12-23)

### Added

- A static reservation can be moved to another subnet. When the address
  typed into a reservation on the DHCPv4 or DHCPv6 page is not in the
  subnet of the tab but in another one of the configuration, the page asks
  whether to move the reservation there, with its hostname, its identifier
  and everything the file has for it. As with every other change, nothing
  is written until you save.
- When the other subnet already has a reservation for that client, or
  reserves the address for another one, the page says so, shows that
  reservation and offers to go there to edit it.

An address that is in no subnet of the configuration is refused as before.

## 0.15.3-r1 (2026-12-21)

The Overview page took 6 to 30 seconds to open on the owner's routers, a
high availability pair whose system log held 50 MB.

### Fixed

- The Overview page read the whole system log for its thirty Kea
  messages, and tested each of its lines against a pattern it built anew
  for every line: 26 seconds for 355,000 lines. The pattern is built
  once, and only the last 5000 messages of the log are read, more only
  when they hold too few of Kea's.
- The page waited for the log and for the check of the files before it
  showed anything, and all its calls went to the router as one request,
  which LuCI gives up after 20 seconds. It is now shown at once; the
  check and the log fill in their sections when they arrive.

### Changed

- The DHCPv4 configuration that Setup and `setup-from-dnsmasq` make logs
  the commands Kea receives at WARN instead of INFO (logger
  `kea-dhcp4.commands`). With high availability Kea logged a line for
  every heartbeat of its partner and every question of `ha-cluster`,
  about 340,000 lines a week, which pushed everything else out of the
  system log. A configuration already written is not changed; the same
  logger can be added to it on the Configuration page.

## 0.15.2-r1 (2026-11-26)

After an external audit of `0.15.1` (findings F-LUCIKEA-01 to 04), each
finding checked against the code and against Kea 3.0.4 first, and a
second reading of the fixes (R-LUCIKEA-01).

### Security

- The lines of a configuration shown under "Show changes" went into the
  page as HTML. A host name with markup in a reservation, taken over from
  a lease with "Reserve IP", could therefore run as script in the page of
  the administrator who looked at the changes. Kea 3.0.4 strips markup
  from the name a client sends, but not from a lease another server of a
  high availability pair passes on. These lines, and a few more texts, are
  now shown as text, and a test checks every page for a string given to
  LuCI as HTML.
- "Reserve IP" and the import of static leases refuse a host name that is
  not one: letters, digits, `-` and `_`, joined by dots. Moving the leases
  of dnsmasq leaves such a name out.
- An include directive written with blanks or line ends inside it, such as
  `<? include "/etc/shadow" ?>`, was not checked; Kea accepts it. Every
  `<?` of a text is now checked as a directive. An escape such as `\u0069`
  no longer hides the run_script hook in a text with an include, nor does
  a blank around the path of the library, which Kea trims.
- A reader got a secret unmasked when a comment stood between its name and
  the colon, or when its name was written with escapes. The masking now
  reads the text as Kea's lexer does, and also masks secrets written out
  in comments.
- Kea's check and log quote a string they cannot read as it is written,
  also a password. For readers, the output of the check and the log lines
  have every secret of the files in `/etc/kea` masked.
- The lock around changes of the Kea files is now
  `/var/run/luci-app-kea/config.lock`, in a directory only root can
  change. In `/var/lock`, which anyone can write to, another user could
  hold it or put a pipe in its place, and every save would wait.

### Fixed

- The raw editor and the JSON fields of the editors turned entities in the
  text into characters, so `&amp;` was saved as `&`. They now take the text
  as it is.
- The Setup page and `setup-from-dnsmasq` took a file for the unchanged
  example when `apk audit` failed, since it then prints nothing. A failure
  now counts as a file of the user's own, which is not replaced.
- The lease file of dnsmasq is read only when it is a plain file of root's
  own, no link, of at most 4 MiB, so that a pipe or a huge file in its
  place cannot block rpcd.
- The DHCPv4 editor listed an interface it newly makes Kea listen on by its
  device alone, like the generator before `0.15.1`. It now lists it with
  the interface's own address, such as `br-lan/192.168.1.1`. Entries
  already in the file stay as they are written; before, a second entry of
  one device, such as `br-lan/192.168.1.2`, was dropped on a save.

## 0.15.1-r1 (2026-11-23)

### Fixed

- The configuration made from dnsmasq's settings listed each interface by
  its device alone, such as `br-lan`. Kea then opens a socket for every
  IPv4 address of the device, and on a node of a cluster the virtual
  addresses are among them: with three addresses, each request of a client
  was taken three times and answered up to three times (Kea warns with
  DHCPSRV_MULTIPLE_RAW_SOCKETS_PER_IFACE). It now lists the device with the
  router's own address, such as `br-lan/192.168.1.1`. A file written by
  `0.15.0` is not changed by this; change the entries on the Configuration
  page.

## 0.15.0-r1 (2026-11-22)

For a router that moves its DHCPv4 service from dnsmasq to Kea.

### Added

- The Setup page, and the command
  `/usr/libexec/luci-app-kea/setup-from-dnsmasq [--dry-run] [--cluster FILE|-]`
  that ha-cluster runs when a cluster switches to Kea. Both make the
  DHCPv4 configuration of Kea from what dnsmasq is set up to serve: a
  subnet with its address pool for every interface, the lease time, the
  router, DNS server and domain the clients get (the virtual address of a
  cluster where there is one), the options of the pool that have a Kea
  counterpart, and with ha-cluster a pair of Kea servers in hot standby.
  What does not translate is listed. The file is written only while it is
  missing or still the example the Kea package installed, checked by Kea
  first, with the example kept as a backup. A file someone has changed is
  never replaced by the command; the page replaces it only after the user
  confirmed it, and keeps it as a backup.
- `import-dnsmasq --leases [--leases-file FILE]`, and a button on the Setup
  page: the leases dnsmasq has given out go into a running kea-dhcp4, so
  that its clients keep their addresses. `--leases-file` reads a copy of
  dnsmasq's lease file that a caller saved before switching dnsmasq's DHCP
  off.
- A note on Overview and Services while the DHCPv4 server of Kea is not
  set up: no file, the example of the package, no interface to listen on,
  or no subnet.
- A warning for a subnet bound to an interface that Kea does not listen
  on: Kea takes such a file and answers nobody there.

## 0.14.0-r1 (2026-11-22)

After an external audit of `0.11.0` and `0.13.0` (findings CA-LUCIKEA-01
to 03). The changes matter most where LuCI has users other than root.

### Security

- Texts from the router are shown as text everywhere: leases, log lines,
  the output of Kea's check, configuration values in tabs, notices and
  warnings, the static leases of the import. Before, most of them went into
  the page as HTML. Kea 3.0.4 strips a host name with markup that a DHCP
  client sends, so this mattered for a configuration that turns that off,
  for leases that reach Kea another way, and for text from the files.
- A user with read access to the application gets the configuration
  files with their passwords and secrets masked (TSIG keys, the clients of
  the control agent, high availability peers, database connections). A
  user who may change the files gets them as they are, through the new
  write-level method `getConfigRaw`. A text with a masked secret is not
  saved.
- A configuration file may include only a `*.json` or `*.conf` file
  directly in `/etc/kea`, not a link; and the run_script hook may run only
  a script in `/usr/share/kea/scripts`. Both are refused before Kea checks
  the text: Kea's check runs as root and its errors would tell about other
  files of the router.

### Changed

- dnsmasq and odhcpd are no longer stopped or taken out of the boot
  sequence from the Services page or the backend: dnsmasq is the DNS
  server of most routers, odhcpd sends the IPv6 router advertisements. The
  page points to LuCI's settings of the interfaces, where their DHCP is
  switched off for the interfaces Kea serves. Start, restart and enabling
  autostart remain.
- The High availability tab takes a port from 1024 up in a peer URL:
  `ha-cluster` opens that port in the firewall between the nodes.

## 0.13.0-r1 (2026-11-22)

### Added

- The switch "Client names in DNS" on the Global settings tab of the DHCPv4
  and DHCPv6 pages, for routers that have the packages
  `kea-hook-run-script` and `kea-dnsmasq-hosts`. Under dnsmasq the names of
  DHCP clients answer in the local DNS; under Kea nothing gave them to
  dnsmasq. With the switch on, Kea tells `kea-dnsmasq-hosts` about every
  lease through its run_script hook, and that package keeps a hosts file
  for dnsmasq. The switch writes or removes that one hook entry and leaves
  any other alone. It is shown only when both packages are installed, or
  when the file has the entry without them, so that it can be switched
  off. Kea loads the hook when it restarts, which Save & Apply does.

## 0.12.0-r1 (2026-11-22)

### Added

- The leases of Kea on the status overview of LuCI (Status, Overview), in
  a section of their own next to "DHCP Leases", which shows the leases of
  dnsmasq and odhcpd only. Two tables, as in that section: the DHCPv4 and
  the DHCPv6 leases in use, with interface, hostname, address, MAC address
  or DUID and IAID, and the remaining time. The section is hidden when Kea
  keeps no leases.
- A button "Reserve IP" on each lease, as LuCI has for dnsmasq: it
  reserves the address in Kea for that client, with a hostname that can be
  changed first, and makes a running Kea read the file. It goes through
  the checks of the import and is greyed out when Kea already reserves an
  address for the client, or the address for another one.
- The same tables on the Overview page of the application, with the
  number of leases in use and the ten given out last of each protocol, and
  a link to the Leases page.

## 0.11.0-r1 (2026-11-22)

For other packages that switch a router from dnsmasq to Kea, such as
`ha-cluster`.

### Added

- `/usr/libexec/luci-app-kea/import-dnsmasq`: the import of the static
  leases of `/etc/config/dhcp`, as on the Import page, from a shell. Without
  arguments it imports what is ready; `--include-review` adds the leases
  that lose a setting Kea cannot express; `--dry-run` writes nothing. It
  prints what it did and what it left as JSON, exits with 0 when done or
  when there was nothing to do, 1 when it wrote nothing, 2 for an unknown
  argument, and needs neither rpcd nor LuCI. It does not reload Kea.
- After the application starts, restarts, reloads or stops Kea, it sends
  the procd event `kea.service` with the action, so that another package
  can act on it with a trigger of its own.

### Changed

- Every change of a Kea configuration file, from the pages or from the new
  command, takes a lock, so that two writers do not lose each other's
  change. A save waits up to ten seconds for another one to finish.

## 0.10.1-r1 (2026-11-21)

### Fixed

- On a router with `luci-app-ha-cluster` installed, opening the DHCPv4 or
  DHCPv6 page stopped all of LuCI for 30 seconds, and the button that fills
  the High availability tab from the cluster never appeared. The pages
  asked for the nodes of the cluster through the backend, which runs in the
  same process that answers for `ha-cluster` and so waited for itself. They
  now ask `ha-cluster` directly. Since `0.9.0`.

## 0.10.0-r1 (2026-11-21)

Includes the fix made as `0.9.1-r1`, which was not released on its own.

### Added

- For routers that run `ha-cluster` with Kea as the DHCP server of the
  cluster. That package keeps the firewall open for the ports of the peer
  URLs and takes them from the Kea files. Whenever the application starts,
  restarts or reloads Kea, it now has `ha-cluster` look at its firewall
  rules again (`/etc/init.d/ha-cluster firewall`), so that a changed port
  is let through without a second step, and says so in its report. No
  daemon of the cluster is started, stopped or signalled by this. It needs
  a version of `ha-cluster` that has the command; with an older one, or
  without `ha-cluster`, nothing changes.

### Fixed

- The High availability tab accepted a peer URL without a port, such as
  `http://192.168.1.2/`. Kea accepts it too, and then the servers never
  meet: each listens on a port chosen at random, cannot reach the other,
  and serves as if it were alone. The tab now asks for a port, and a file
  that already has such a URL gets a warning on Overview and on its page.

## 0.9.0-r1 (2026-11-20)

Tagged `v0.9.0` on 2026-11-21. The release workflow built the package from
the tag, tested it and prepared the release.

### Added

- **Retries for the sockets.** Kea opens its sockets once, when it starts.
  Started at boot before its interface is ready, it keeps running and never
  listens. The DHCPv4 and DHCPv6 pages now write the two parameters that
  make it try again (`service-sockets-max-retries` 60,
  `service-sockets-retry-wait-time` 2000) when they make Kea listen on an
  interface and the file has neither. Both are fields of the Global
  settings tab. A file that names interfaces and has no retries gets a
  warning.
- **What a running daemon is doing.** Overview and Services ask the running
  DHCP daemons whether their sockets are open, and show the state of high
  availability: mode, role and state of this server and of its partner. A
  daemon that could not open a socket is named at the top of Overview, with
  the interface and the reason Kea gives.
- **Fill in from ha-cluster** on the High availability tab, when the
  `ha-cluster` package is installed and knows this node and a partner: the
  name of this server and the peers, with their URLs and roles, are taken
  from the cluster. Nothing is saved until you save. The application does
  not depend on `ha-cluster`.

### Changed

- The package depends on `ucode-mod-socket`, which `apk` installs with it.
- The example URLs of the High availability tab use port 8001. DHCPv4 and
  DHCPv6 need a port each; the fill-in uses 8001 and 8002.

### Upgrade notes

After the upgrade, a configuration that listens on an interface without
retries shows a warning on Overview and on its page. Set **Socket Retries**
and **Socket Retry Wait** on the Global settings tab, for example 60 and
2000, and save. No file is changed by the upgrade itself.

## 0.8.0-r1 (2026-11-19)

Tagged `v0.8.0` on 2026-11-20. The release workflow built the package from
the tag, tested it and prepared the release.

### Added

- A warning for a configuration that Kea accepts when it checks it and does
  not start with: a lease file outside `/var/lib/kea`, or a log file outside
  `/var/log/kea`. It is shown on **Overview**, on the **DHCPv4** and
  **DHCPv6** pages, on the **Configuration** page, and after a save. A save
  is never refused for it.
- **Save & Apply** asks before it reloads a running daemon with such a
  configuration. With the answer no, the file stays saved and the daemon
  keeps running with its previous configuration.
- **Overview** says which daemons write their log to a file instead of the
  system log, and when that file is in a directory that does not exist, so
  that nothing is logged at all. That is the case with the configuration
  files shipped with Kea.
- **Log Output** on the Global settings tab of the DHCPv4 and DHCPv6 pages
  moves the loggers of the daemon to the system log.
- **Services** shows what dnsmasq and odhcpd are configured to serve: DHCPv4
  and DHCPv6 by interface, router advertisements, DNS. It asks before
  stopping dnsmasq where it is the DNS server, and odhcpd where it sends
  router advertisements.

### Fixed

- **Overview** shows the severity of the Kea messages that reach the system
  log through procd: what a daemon prints while it starts, and everything
  when a logger writes to the standard output. They were shown as one text
  with Kea's own time in front.
- The warning about a second DHCP server on an interface no longer suggests
  stopping dnsmasq or odhcpd, and it follows `maindhcp` of odhcpd.

### Upgrade notes

Nothing to do. The new warnings and notes may appear for a configuration
that was there before the upgrade; no file is changed by the upgrade.

## 0.7.0-r1 (2026-11-13)

Released on 2026-11-17 as `v0.7.0`, the first release. The versions below
it were development versions without a release.

### Added

- **Leases** page: the DHCPv4 and DHCPv6 leases in use, with remaining time,
  read from the lease files of Kea.
- **Overview** shows the Kea version and the recent Kea messages of the
  system log.

### Changed

- **Overview** folds the output Kea prints for a configuration file it
  accepts.

## 0.6.0-r1 (2026-11-13)

### Added

- **High availability** tab on the DHCPv4 and DHCPv6 pages, when
  `kea-hook-ha` is installed: mode, peers, timers, and every other parameter
  of the hook as JSON.

### Changed

- The DHCPv4 and DHCPv6 configuration files are checked with the hook
  libraries loaded (`kea-dhcp4 -T`). A file with wrong hook parameters, which
  used to be saved and then kept the daemon from starting, is now refused.
- When Kea refuses a file, the reason is shown first.

### Fixed

- A save that Kea refused discarded what had been typed, on the DHCPv4 and
  DHCPv6 pages and in the raw editor.

## 0.5.0-r1 (2026-11-12)

### Added

- Every address pool and prefix delegation pool of a subnet can be edited,
  added and deleted. Before, only the first one was shown.
- Every DHCP option of a subnet, and the global options, as a list of name
  or code and value.
- **Global settings** tab: timers, lease file cleanup interval, global
  options.
- Subnets inside shared networks have tabs.
- A value Kea would refuse is marked while it is typed, with the reason.
- A warning when OpenWrt already serves DHCP on an interface that is
  enabled for Kea.
- **Show changes** lists the lines of the file a save would change, on the
  DHCPv4 and DHCPv6 pages and in the raw editor.
- The raw editor reports a JSON syntax error while typing.

## 0.4.0-r1 (2026-11-12)

### Added

- The import of OpenWrt static leases handles DHCPv6: DUIDs, and the IPv6
  token (`hostid`) combined with the prefix of the Kea subnet.
- Each static lease gets a state and, where it cannot be imported, the
  reason. You choose what to import.
- A disabled static lease is imported as a disabled reservation.

### Fixed

- A static lease with both `mac`/`ip` and `duid`/`hostid`, the usual form in
  OpenWrt, lost its DHCPv4 half in the import.
- DUIDs in the OpenWrt notation without colons were rejected.

### Removed

- `/etc/kea/luci-reservations.json` is no longer read or written. Static
  leases that cannot be imported stay where they are, in `/etc/config/dhcp`.

### Upgrade notes

- `/etc/kea/luci-reservations.json` from an earlier version can be deleted.

## 0.3.0-r1 (2026-11-12)

### Changed

- The backend is an rpcd ucode plugin instead of a shell script. The pages
  did not change.
- `kea-lfc` is a dependency: the configuration files shipped with Kea enable
  lease file cleanup, and the DHCP daemons do not start without it.
- Whether a Kea daemon runs is taken from procd.
- The check on the Overview page covers the control agent configuration.

### Fixed

- Backups made within one second could be listed in the wrong order.
- Enabling a component that had no section in `/etc/config/kea` reported
  success without writing anything.
- An interface configured with `ipaddr` and `netmask` was not matched to its
  Kea subnet.

## 0.2.0-r1 (2026-11-11)

### Changed

- The DHCPv4 and DHCPv6 pages change only what was edited. Before, they
  rebuilt every subnet from the form and dropped everything the form did not
  show: additional pools, other options, relay settings, reservation fields.
- A reservation that is switched off is kept in the file instead of deleted.
- The example entries of the configuration shipped with Kea are removed only
  on request, with a confirmation.
- **Save & Apply** validates, saves, reloads Kea and reports whether the
  daemon is still running.

### Added

- A backup of the previous file on every write, the ten newest kept in
  `/etc/kea/backups/`, and a restore control in the raw editor.
- DHCPv4 reservations by client ID, DUID, circuit ID or flex ID.
- A notice when saving will remove comments from a file.

### Fixed

- The raw editor changed a file on every save, even without edits.
- Files with `#` comments could not be opened on the DHCPv4 and DHCPv6
  pages.
- The DHCPv6 page offered "Client ID" as a reservation identifier, which Kea
  does not support.
- A new subnet could get the ID of an existing one.

## 0.1.0-r2 (2026-11-11)

### Changed

- Package metadata: project URL, description, license file, maintainer.
- Stable page addresses (`overview`, `services`, `dhcp4`, `dhcp6`,
  `configuration`, `import-dnsmasq`); earlier addresses no longer exist.
- The ACL grants only the methods of the application.

### Removed

- Ten unused copies of the pages.

## 0.1.0-r1 (May 2026)

First build: Overview, Services, DHCPv4, DHCPv6, raw configuration editor
and a first import of DHCPv4 static leases.
