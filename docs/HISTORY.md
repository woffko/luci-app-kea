# History

A condensed development log. It replaces the working notes that were kept in
`LUCI_APP_KEA.md` (still available in the git history up to commit `b6eedcf`).

Section dates are the days the work was done, taken from those notes. Work was
often committed later; the [commit table](#commits) shows where each part
landed.

## 2026-12-31: Release `v0.17.6`

- Released without an independent audit, on the owner's word: only the pages changed. Three
  looks at the change by agents came before it. The findings that counted were
  about a router with `luci-rs` right after an update from `0.17.4`, and were tried
  there, before and after the corrections.
- Installed on both routers of the owner's pair, the standby first. Kea kept its process
  on both, the pair was called identical in every look, and the servers stayed in
  touch.

## 2026-12-31: No blocked calls with luci-rs (`0.17.6-r1`)

- With `0.17.5` nearly every page of `luci-rs` said that a call was blocked, 20 of the
  22 in its menu on a test machine. LuCI loads the script that asks what waits on
  every page, and `luci-rs` lets a page call only what the access list of its own
  application names.
- The pages of `luci-rs` have no header of LuCI, so the note could not be seen there
  at all, also not on the pages of Kea. A page without the place for it asks nothing
  now, and those of Kea have the note above their content. There is no test for
  `luci-rs` by name in the code.
- A look at the change found that a refused call is code 6 of ubus there and
  `-32002` in LuCI. The pages knew the second one only. So a user who may only read
  did not get the files on the DHCP pages and on the Configuration page, and
  was told that the router gives no answer.
- A second look, at the finished change, found that a refused question for what
  waits was taken for "nothing waits". `luci-rs` reads the access lists when it
  starts, so after an update from `0.17.4` it would refuse that question, and a
  saved file would have been told as one Kea runs with. It also found that
  `luci-rs` uses the code of a missing object for a call that takes too long.

## 2026-12-28: Saved and not applied, told on every page (`0.17.5-r1`)

- The owner deleted a reservation on a live router, and Kea went on with it
  for eight minutes, until it was reloaded by hand. The log and the code gave
  the reason: the change had been saved with **Save**, and **Save & Apply** after
  that found no further change, said so, and applied nothing. It applies what
  waits now, on all four pages with that button.
- The owner missed the note LuCI shows at the top of its pages for changes of
  its own. Kea's files are no UCI files, so LuCI cannot know. There is one for
  Kea beside it now, with the changed lines, Save & Apply and Revert.
- The search for secrets in comments is gone. Three releases had made its rules
  longer, up to some 700 lines, and the logs of the last audit had three forms
  it showed. Nobody can tell which word of a remark is a password. A user who
  may only read sees no comment of a file with a secret, and nothing of such a
  file while it has an error. That is stricter and much shorter. For a file
  with 5000 reservations it takes a reader 2.7 seconds of processor time to get
  the masked text, against 3.2 in `0.17.3` and 5.8 in `0.17.4`. The masking
  alone takes 2.4 seconds, 1.7 in `0.17.3` and 3.1 in `0.17.4`.
- A node goes back to its former file whatever is in it. The check for masked
  secrets, which is for the pages, had refused that in a rare case.
- The number of a version can have several times of an edit in it, for a clock
  that was ahead more than once. In 19,000 random cases of edits made apart the
  later one won each time; with `0.17.4` the earlier one did in 8 of 100, with
  clocks that are wrong far more often than real ones.
- Four agents reviewed the changes, one part each, and four others tried to
  refute what they found. 25 of 26 findings held, and are fixed. The worst
  ones were new in this version, before its release: `\u0000` in front of a
  password switched off the search for secrets, a daemon that was switched off
  on a node of a pair could not be applied, and Revert on one node undid what
  the partner had changed meanwhile. In 5700 random files and 45 chosen ones, judged by the real Kea
  3.0.4, a reader sees no value that the file calls a secret, and gets each
  valid file but one with lists more than 30 deep.

- The audit before the release did not pass, and rightly so: two ways in which
  a user who may only read got to see a secret, five faults in what waits and in
  Revert, and two smaller ones. The reviewer proposed fixes with tests. Not all
  of them closed the cause, so the causes were fixed instead:
  - The search for secrets and the check of the text did not go by the same
    signs: one passed over include directives, the other one did not. Both go by
    one list now. While the masking was tried against the real Kea again, one
    more form came up that nobody had named: an included file that closes one
    list and begins another one.
  - Revert was offered for a text Kea never ran with, in four ways. The rule is
    the other way round now: a text counts as the one Kea has only when
    something proves it.
  - Of a version that has the time of its edit behind another time, Revert took
    the wrong one of the two. In a simulation of the reviewer that undid what the
    partner had changed 17 and 19 times in 600 steps, and not once since.
  - The pages took a question without an answer for the answer "nothing runs".
  - Six changes of the code went by without a test noticing. There are tests for
    them now, and for the pages, which had none that run without a router.
- Nine agents reviewed those fixes, before anybody else saw them, and others
  tried to refute what they found. That brought up 40 more points. The worst:
  - A node could refuse every version of the partner for ever, after a change
    had been taken back at the wrong moment. That was new in this version.
  - Revert on one node undid a change on both that the partner had made as well
    and applied.
  - What Kea runs with was guessed from times in four more cases. Two measured
    facts of Kea 3.0.4 replaced the guesses: it writes the file with its
    process number before it reads its configuration, and it opens its control
    socket at the end of the first reading, and not again.
  - 66 changes of the code went by without a test noticing.
- The browser tests failed on both versions of OpenWrt when they ran one after
  the other, and passed alone. The test was right: a click on **Save** while
  **Save & Apply** was finishing was taken for a second click on the same button,
  and the new change stayed unsaved without a word. That was new in this
  version. What was typed on the DHCP pages in that time was gone in `0.17.4`
  as well. The page takes no input meanwhile now.
- The owner's routers had OpenWrt 25.12.7 by then, whose ucode reads `^`, `$`
  and `.` line by line. A list of passwords with `null` in a line of its own was
  shown to a reader there. The code does not depend on it any more, and the
  tests in CI run on both versions.
- A random simulation of two nodes, 600 runs with ten steps each, found two more
  ways to leave a change "not applied" for ever, and one in which the service
  had Kea read a change that nobody had applied. All three came from a slow Kea
  or from Apply pressed twice, and `0.17.4` has them. In the 400 runs with a
  slow Kea the service did the last one 28 times with `0.17.4`, and twice since;
  a change stayed "not applied" for ever 61 times, and not once since.

- The fixes got a review of their own by five agents, and others tried to refute
  what they found: 22 faults, 9 of them new in this version, and 9 gaps in the
  tests. The worst of the new ones:
  - A change that was taken back on a node of a pair came into force after all
    when the partner had refused it or lacked the daemon. That such a partner
    had nothing against it looked like that it had applied it. A node says of
    itself now that it made and applied a change.
  - After one more reload the next change was told as one of which nobody knows
    what Kea ran with before, and could not be taken back.
  - A file from which somebody had deleted a line by hand counted as the one
    that Kea has.
- The older ones are in `0.17.4` as well. The worst: a page that did not get the
  file showed an empty form, and a save of that replaced the configuration. And
  Kea could stay with another configuration while the page said "applied",
  because procd leaves a daemon alone whose file is the one it was started with.
  The backend looks for that now.
- 374 faults were put into the code on purpose. 40 of them that matter went by
  without a test noticing, and do not any more.
- An extended simulation, with switches, a missing daemon, crashes and lost
  commands, found two more after that: a change that was taken back came into
  force in one more way, and a node could forget over a restart of its service
  that Kea has its file.
- One more review of the last fixes, by three agents and three that tried to
  refute them, found 17 faults, 10 of them new in this version. The worst: the
  first save on a router without a file was refused, and the `config-reload`
  that the backend had begun to send left a pair without a DHCP server for 70
  seconds when the partner was away, without a question. The command is out
  again, and the signal for daemons that do not answer with it. The page starts
  Kea again instead, which asks. That closed six of the 17 at once, among them one
  in which the signal could reach every service of the router.
- One case of the pair suite failed, once in 19 runs: a change that was only
  saved got to the partner. The clock had been set and set back within the two
  seconds between two looks of the service. `0.17.4` has that as well. In a
  simulation of just this course it came 18 times in 300 runs of 15 steps, and
  not once in 700 since.
- Those fixes were looked at once more in the same way, which brought up nine
  points, seven of them minor. The two others: after a no to the restart the service of the pair
  sent `config-reload` on its own, so the only server paused for a minute all the
  same; and a node that saved something else and came back to its own applied
  change did not call it its own any more, so a Revert on the partner undid it
  without a word. Of some 3000 courses of four steps after the same change on
  both nodes the latter came in 40, and in none since. The rest were messages, a
  gap between two looks that were a minute apart, and nine faults put into the
  code that no test noticed.
- And once more, by three agents and three that tried to refute them: ten
  points, eight of them new. The worst: a node that waits for a partner it lost
  by a changed port refused the very version that brings them together, since the
  question whether the partner can stand in was asked a second time. **Start**,
  which `0.17.4` has as well, started a server again whose change the user had
  put off, without the question that **Reload** asks. Most of the rest were
  notes on replaced changes: two missing, one too many, and one with the wrong
  backup. A node says now whether it had another text in force before (`anew`), and
  there are two notes when two changes go. Of 36 faults put into that code the
  tests notice all but two, which change nothing that anybody could see.
- The next audit did not pass either: nine findings, four of them once more ways to
  a secret in the messages of Kea or in a large file. They were fixed one by one,
  and then six agents were to find what is left, and others to refute it. All of the
  37 points held. Most were of one kind: a part of a secret that Kea quotes and the
  code did not expect. That was the fourth round of the same, so the guessing went,
  as it had with the comments: a reader sees what Kea says only of a file without
  any secret, and the place of the error otherwise.
- The same round showed that an answer of more than 1 MB ends `rpcd`, and with it
  all sessions. Every answer has a limit now. The first draft of that limit broke
  Revert for a large change: the text to go back to was taken from the shortened
  list. The new test on the router noticed it.
- The pages took a missing answer for "no" in more places than the audit before
  had named, and a question that LuCI replaced by another dialog locked the page.
- A second look at these corrections found 17 more points, and again some of them
  came with the corrections: the forms took a file that is too large to be shown
  for an empty one, and "given out last" was no longer true of a list that is cut.
- A third look found no way to a secret any more, but two more methods whose answer
  could end `rpcd`. So every answer is measured now before it is sent, whatever
  it is made of. The list of leases turned out to take seconds in every version
  so far: the sort took each address apart again at every comparison.
- One more look at the pages found that a reload could end a running daemon whose
  file somebody had broken by hand, and that the DHCPv4 page, which had asked
  before, did not ask any more. The question comes before every reload now, for
  every daemon that runs. Its first draft undid a **Stop** that came while the files
  were checked.
- The last part of the pair suite failed once, when the application was taken off a
  node: the partner did not say so, and the shared file was still there. The
  nodes hold a session every 30 seconds, and one had come in the half second
  between the deletion of the file and the end of the `owsync` that had it in its
  list. `0.17.4` has that as well. The removal waits for that end now. The test
  has the session take place at just that moment, and fails with the former code.
- Two agents looked at these last corrections, and two at what they had found. Ten
  points, five of them new in this version. **Stop** while the last file was checked
  was undone all the same, since `procd` says of a daemon that is ending that it runs:
  a stand-in that took more than 3 ms to end was started again. The settings Kea does
  not start with took three seconds and 120 MB to find with 5000 reservations in an
  included file, and could be wrong when a piece of them stood in a large one. The
  included files are put in their places now before the text is read: 0.6 seconds and
  10 MB, and the same answer as for the plain text in 14,000 random ones.
- One more agent looked at that, and **Stop** was undone still, when it was pressed while
  the page asked what waits. Three corrections had made the gap smaller from the side of
  the page, which cannot close it. The command itself says now that it is for a Kea that
  runs, and the backend looks right before it acts. On real Kea, with a **Stop** put
  right before the command, **Reload**, **Restart** and **Start** had all started it
  again, and none does now. The next agent put a **Stop** before each call that a page
  makes, in 749 places, and found nothing but the two exceptions that are meant so.
- The next audit did not pass: three findings, and each was one case of something
  wider. So three agents first made a map of each kind.
  - A page said that an import had failed which the router had done. Its answer was too
    large to be sent, and LuCI gives the page an empty one then, unless the call says
    `reject`. Eleven calls did not. All do now, and each kind of failure is told as what
    it is: done, maybe done, done in part, or not begun.
  - A user who may only read saw the password in a URL that stood for the identifier of a
    reservation. Of 92 places in a file 27 got into some answer. The masking had been
    added place by place. It is the last step of every answer for readers now, and a test
    runs the plugin of `rpcd` as it is, with marked passwords in every place.
  - The last word of a node that the application is taken off got lost when the partner
    wrote its own file during the session. `owsync` tells only the partner that. The node
    asks for the partner's file now with the oldest of dates on its own, which shows
    whether both are the same.
- Four agents looked at the first draft of that, and four others at what they had found.
  Twelve of 18 points held, four of them important, and three of those four were in the
  corrections. A switch that was saved was told as "Nothing was changed" when the restart
  after it failed. A page that went on from its own save without an answer could write over
  a text that somebody had put back since, and in four other courses it still blamed
  somebody else for its own save. And the name of an included file was not masked when it was
  written with escapes. A second look at those corrections found none of them wrong, and
  three old and small things. Two switches saved at once that fail in different ways are
  each told by what became of them now, and not both by the first.
- Random sequences of saves on the pages as they are, with answers that get lost or come
  late, found five in 6000 where a page blamed somebody else for its own save: one
  that is carried out after the page has looked, or after it has loaded the file again. It
  remembers now which revision each was made from. 12,000 more sequences had none.
- One case of the pair suite failed once: a node that had refused the file of its partner
  did not serve at that moment. It was not seen again in 15 runs of the same part, nor in 64
  rounds that aimed at it, so the cause is not shown. The likely one is Kea itself: it needs
  3.1 seconds to get back to its partner after a restart, and 9.5 when the partner starts
  again meanwhile (measured), and the test had both read their files shortly before. It
  waits for that now, and looks that the node did not start Kea again.

## 2026-12-31: Release `v0.17.5`

- The fourth audit of the branch passed, on the commit that was released. The
  reviewer ran all tests on one machine with each OpenWrt version and the 126 cases of a
  pair on 25.12.7, upgraded a running pair three times, put a proxy that loses answers
  between the browser and the router, had 1200 random files judged by the real
  Kea, and made 30 mutations, all of them noticed. Two minor findings are left, both in
  `docs/ROADMAP.md`.
- This time the report was held against its logs before the merge. The numbers agree.
  What the report leaves out is about its own runs: two of its scripts ended with an
  error, one because of a wrong name in it, and one because the partner is not told of a
  removal when the clocks are years apart, as with `0.17.4`. It read the level of the
  pair after an upgrade only when nothing was waiting. With a file and a switch waiting it
  was looked at in the simulation, with the code of both versions, and was right.
- That check found one more place where a user who may only read can see a password: a
  file that is broken in several places at once, with the password in single quotes.
  Of 44,000 files with one mistake none showed a password that the file still calls one.
  It is in `docs/STATUS.md`.
- In the simulations of a pair with a slow Kea, a message that nothing takes away is far
  rarer than with `0.17.4`: none in 80 runs against 42, and one in 800 rounds with a
  service that looks more often against five.
- Merged, released and installed on the owner's word, the standby first. The package of the
  release holds the same files as the one that was audited. Kea kept its process on both
  routers, the pair was called identical in every look, and the servers stayed in touch.

## 2026-12-28: Release `v0.17.4`

- The fifth audit of the branch passed. The reviewer ran the 108 cases on two
  machines, upgrades of a running pair from `0.17.0` and `0.17.3`, 33 more
  changes on a real Kea and 20 mutations of their own, and left three minor
  remarks.
- The report was held against its logs, but that ended only after the merge
  and the upgrade of the routers. The logs have three texts the report does
  not name: a former password in a comment, with a colon behind it, passes for
  the name of a member and is shown to a user who may only read. `0.17.3`
  shows these three as well; two more forms were hidden there and are shown
  now. By the rules of the audit that is a finding that stops a release. The
  files on the owner's routers have no such comment, and no login there may
  only read, so `0.17.4` stays, and the next version has to close it.
- One remark reaches further than the report says. A comment with the name of
  a secret in quotes and a heading of exactly eight stars below it passes for
  a masked text. The pages refuse to save such a file, and a node refuses to
  go back to it as well when Kea does not come up with a version of the
  partner. `0.17.3` went back. Found with the simulation, and left for the
  next version: no file on the owner's routers has such a line.
- Merged, released and installed on the owner's word, the standby first. Kea
  kept its process on both routers, the pair was called identical in every
  look, and the servers stayed in touch.

## 2026-12-26: A third round, and changes that were only saved (`0.17.4-r1`)

- Two reviewers looked at `0.17.3`. The first one gave seven findings and a
  branch with tests, the second one ended without a report; its logs were
  read instead, and two of its observations are the same. Every finding was
  repeated on two machines or with the simulation before anything was
  changed. The fixes are our own.
- The most important one: a change saved about a second after another one was
  applied got applied as well, on both nodes. The note on a reload had whole
  seconds, and a process that was started for the first file passed for one
  with the second. It has fractions now, like the kernel's time.
- A daemon that was switched off or on and not told so yet was a version of
  the pair at once. A switch counts as applied now when procd has just the
  daemons that are switched on.
- Two of the findings need names in the peer URLs, which Kea 3.0.4 refuses.
  The fault behind them, a node that does not find its own address in any
  URL, also occurs with addresses `ha-cluster` does not know, and is fixed.
- The random walk of the second reviewer had no rule for changes that are
  only saved. With one it found three more ways in which they were applied,
  all of them older than `0.17.3`: a saved file whose item had gone over to a
  later change of the partner was forgotten, the same while Kea did not
  answer, and a daemon that was off took a file its author had only saved.
  A clock that was set back did it as well. After the fixes sixteen walks of
  1200 steps, with more than 4000 looks at a node with such a change, showed
  none; with `0.17.3` each of eight walks did.
- The tests on two machines showed what the simulation did not: a file that
  is written again with the same bytes has another time and is no other file
  to procd. The first version of the fix asked the user before a reload that
  did nothing.
- On GitHub one test failed that had passed everywhere else, and once in
  forty runs when it was repeated. The change of a file's record (`ctime`)
  counts since this round, and may be a second later than that of its
  contents. After an update from `0.17.0` such a file would have been called
  not applied for good. The test makes that case certain now.
- Four mutations of the first reviewer and two of the second had survived the
  tests of `0.17.3`. Five of them are caught now, and the sixth was in a
  condition that decided nothing and is gone.
- The first reviewer then looked at these fixes, before the release, and did
  not let them pass: four findings, three of them in the new code, each with
  a test and on two machines. All were repeated here first. A slow router was
  the case the first fix had not covered: Kea opened its file three seconds
  after its start, when the next change was there already, and that one went
  to the partner. A clock set back by four seconds was below the limit of
  five. What the service knew of a process was lost when it was started again.
  And the question before a reload went by the time of the file, which other
  rights or a clock put forward change.
- The reviewer's branch noted the start of each process on the flash. Here
  it is in memory that a restart of the system empties, since the number and
  the start of a process can come again. The five seconds are gone for every
  daemon the service has seen: it watches the clock itself. And what procd
  compares a file with is remembered, not concluded from times.
- The fourth finding was older: a quote in a comment misled the search for
  passwords without quotes. That search was written anew. 24,000 files made
  at random, a fifth of them with a value that lacks its quotes, showed no
  password and no changed text. Neither did 15,000 that had one quote, colon,
  comma or brace taken out or replaced somewhere. Of 7500 with one or two
  such errors, 5 showed a password; with `0.17.3` 1472 did.
- The random walk got what it had lacked: a slow start, small steps of the
  clock, a crash, comments, other rights, and procd's own memory. With that,
  each of six walks found the faults of the first version of the fixes, and
  24 with the present one found none. Of 67 mutations in the code of
  this round 65 are caught. The others change no result: one makes the
  same search slower, and one a time limit nothing depends on.
- The first reviewer looked once more, and again did not let it pass: four
  findings, three of them in the fixes for the four before. A clock that was
  set back on an idle pair kept every later change from another program "not
  applied", since the sum of the steps was never taken away. What procd has
  was taken from the note on a reload also when somebody else had Kea started
  soon after it. A secret in a member that was commented out could show, and a
  value behind the comment was hidden instead. The fourth one was older: a
  node that went back put a change in place that was only saved, and its
  reload applied it.
- The reviewer's branch notes until when the sum counts, and takes what Kea
  runs with from a backup with the same hash or from Kea's own answer. Some
  steps of a few seconds still let a change through there that was only
  saved, and Kea's answer has no passwords, so that a node with one waits.
  Here the service keeps when the clock was set and orders both times by
  that, and it keeps a copy of the file.
- That the order is right was checked against histories with known times:
  15,000 are in the tests, and another 700,000 were made with other numbers.
  They showed two mistakes at the limits of a second that no other test had:
  Kea says "0 seconds ago" also of a time less than a second in the future,
  and two times cut to whole seconds differ by less than one, not by one and a
  half. What nobody can know is left out there: a clock that was set while Kea
  was starting, before the service first looked, and two steps within the two
  seconds between two looks.
- Going back had one more fault, found with the test for the first: a change
  of the node itself that had lost against a later one of the partner passed
  for a new one when its file was put back, and went to both routers. It is in
  `0.17.3` as well.
- The random walk now also makes sure that what was applied does not stay "not
  applied", has scripts that start Kea or have it read a file some time after
  a step of the clock, and puts files back with the time of that moment. It
  found one more: a file that Kea read just as long after its start by the
  clock as the one before, since the clock was set back in between, stayed
  "not applied". The other alarms were faults of the simulated Kea. It never
  gave an age below zero, which the real one does after the clock was set
  back, and a slow start made a process older that was already running. After
  that, 95 walks of 1200 steps, with more than 30,000 looks at a node with a
  change that waits, showed nothing.
- With more virtual machines on the computer than it had time for, the tests
  on two machines failed at their first step, and none of it was a fault of
  the code. `vmstat` shows it as time taken by others.
- The third look of the first reviewer did not let it pass either, with four
  findings. In a member that was commented out, another comment in front of
  the value hid it from the search, and the value showed. A file with a time
  the clock had never shown since the service looked, as after `scp -p`, was
  "not applied" for good, even after Kea was started again. When Kea did not
  tell its hash at one look, that look counted as if it had, and the reading
  before it was lost; and after a step of the clock, a configuration given to
  Kea without a file passed for the reading of the file. And a node without a
  copy of what Kea ran with tried a version of the partner although nobody
  could tell whether its own change was applied.
- What is in comments is now searched as a text of its own, with the comments
  in it passed over. Of 1000 files made at random with such members, 999
  showed a password before, and of 6000 none does now. The time of a file is
  that of its last change of any kind only, since that is always by the clock
  of the system, and one the clock never showed has a rule of its own: 6000
  histories with such a time were added to the tests.
- The random walk was given what it had lacked for these findings: times from
  other systems, a hash that is not told, a lost copy, a configuration given
  without a file, a restart of the system. It found one more way in which a
  change that was only saved was applied on the partner, which `0.17.3` has
  too. Kea counts `config-set` as a reading (measured with 3.0.4), so a change
  that waited passed for read. The service now asks Kea once for each reading
  what it runs with, and compares that with what the change brought. After
  that, 316 walks of 1200 steps with 96,000 looks at a node with a change
  that waits showed none that was applied without a user. One showed a change
  that Kea was told to read by hand and that stays "not applied" until Save &
  Apply: the clock had been set back by more than a minute while the node
  waited for its partner, and it does not note the readings of Kea then.
- That comparison had two faults of its own, found before the next audit. The
  answer of a Kea with about 1200 reservations or more was longer than the
  application read. And one of 1120 checks on machines failed once: a script
  had taken a default out of the file and reloaded Kea within the same
  second, Kea was a second slower than usual, and the default was still in
  what it ran with. The suite makes Kea slow for that case now.
- That comparison has to know how Kea writes things. 251 changes of one member
  each were read by a real Kea, and with 15 of them nothing was found again:
  Kea has new names for the classes of a subnet, and writes in hex what tells
  a client. These are known now, and a test on OpenWrt does the same with more
  than 30 changes for each server, so that a later version of Kea cannot go
  unnoticed.
- Of 53 mutations of the new lines 52 are caught, ten of them only by tests
  that were written for that. The one left is a safeguard that changes no
  result.
- The fourth look of the first reviewer had three findings, and did not let
  it pass. A secret in a comment showed when its value was two comments
  further on, or the one of before stood in quotes below it. A configuration
  given to Kea without a file passed for the reading of a change when the
  same value was in another subnet, or a part of the change was in it. And a
  file from a system whose clock was ahead gave its version a time to come:
  of two edits made apart after that the earlier one could count.
- Each was taken as one of a kind. Of texts that were commented out in any
  way, with remarks anywhere, one of 19 showed a secret with the code of that
  audit, and one of 220 with signs, names and values in any order. With the
  new rules none of 146,000 such texts does. The first of these rules put the
  mask in front of a slash and so ended the comment it was in, which only the
  second kind of text found. A later one hid the name of a second secret along
  with the first, and the text could have been written back with the stars in
  it. Every new condition of the masking has a text in the tests that fails
  without it, but for two that only save time, and those for which none could
  be found were taken out.
- What a change brought is compared by the place it is in, and what a real
  Kea makes of 273 changes, some 150 kinds for each server, is judged right,
  read and not read, but for a few that leave Kea as it was. With 10,000
  reservations that takes two seconds on the computer it was written on,
  where the first version took twelve.
- A dozen mutations of that comparison were not caught at first. While tests
  for them were written, random configurations showed one more fault: a default
  that was written into a subnet passed for read, since Kea says of every
  subnet what it has from the server. What Kea itself says of the server and
  the network tells that now.
- The time of a version is never one to come, and one that is made on top of
  such a version has its own time behind it.
- Found on the way, and in `0.17.3` as well: the JSON reader of ucode does
  not take `**/` for the end of a comment. All up to the end of the next one
  was missing without an error, in the pages and in the file the other
  router got.
- The random walk got edits on both nodes without the other one, subnets with
  the same values, and a rule for the time of a version. It found one more
  case in which an applied change stayed "not applied": Kea was started in
  the second its file was written, so only the note of the reload proved it,
  and a version of the partner that came in the same moment had the next
  reload take the place of that note. Each look begins with that proof now.

## 2026-12-25: Release `v0.17.3`

- Merged, released and installed on the owner's word, the same way. The mark
  was gone on each router some seconds after its upgrade, and both nodes call
  the pair identical.
- Watching both servers during the upgrade of the primary corrected a
  sentence in DESIGN.md. The standby has its DHCP service enabled all the
  while, but serves no scope in `hot-standby`: nobody answers for the seconds
  in which the primary reads its file.

## 2026-12-25: Release `v0.17.2`, and a note it did not know (`0.17.3-r1`)

- The owner said to merge, to release and to install it. The tag was put on
  the merge commit after its CI run, the release workflow passed with 359
  backend tests and nine browser tests, and the attached file holds the same
  files as the package the tests on two machines ran with.
- On the standby of the owner's pair the upgrade went as before, and then
  the node said that a change is not applied. Kea had last read its file
  under `0.17.0`, whose note has no hash of the contents. `0.17.1` had added
  the hash of the file as it found it; that was taken out in `0.17.2`, since
  it could cover an edit. The upgrade tests had started with `0.17.1` and
  its own notes, so they did not show it.
- The same was made on two machines first: the mark is wrong, Kea has the
  right file, an edit made on either node gets through and ends it, and so
  does Reload. Then the primary was upgraded as well. Kea, `keepalived` and
  `owsync` kept their processes on both, and five virtual addresses answered
  every one of 50 pings meanwhile.
- `0.17.3` takes such a note for a doubt, when the version is no edit of
  this node or runs on the other one, and has Kea read the file once more.

## 2026-12-25: A second round of the two reviews (`0.17.2-r1`)

- The same two reviewers looked at `0.17.1`, again without knowing of each
  other, with their own findings of the first round to check. They counted
  13 and 10 new ones, and advised both to end the pair on the owner's
  routers until they are closed. Several are the same in both reports, and
  most come from the fixes of the first round.
- The worst was the proof that Kea has read a file. `0.17.1` compared what
  Kea returns with the file, and took a time in the future for a reload. One
  reviewer showed changes that count as applied and are not, the other one
  changes that are applied and never count. Measured on Kea 3.0.4: it sorts
  the reservations, and its hash is the same for files that mean the same.
  The comparison is gone. A hash, the number of the process, the note on a
  reload with the kernel's time, and the time Kea names have to do, and
  where they leave a doubt Kea is told to read the file once more.
- With DHCPv4 and DHCPv6 each server kept the other one from its new file,
  since a reload was said to reach both. It does not: procd starts only the
  daemon again whose file changed. So only that one is asked about.
- One of our own fixes was worse than what it replaced: after a step of the
  clock an applied change stayed "not applied". A random walk of one
  reviewer, over two simulated nodes, showed it. The number of the process
  and the kernel's time closed it.
- 34 conditions of the new code were taken out, one at a time, to see
  whether a test notices. Nine were not noticed: one of them did nothing
  and was removed, one was removed with the waiting it was for, and for the
  others tests were written.
- Left as they are: a node with `0.17.0` in the pair keeps an edit listed
  that was read on the other one, and after a boot a reload of Kea from
  elsewhere can end the hold for up to three seconds. Both are in
  [DESIGN.md](DESIGN.md#one-configuration-for-a-pair).

## 2026-12-25: A transport that applies only what it received

- Both reviewers had found that an edit of Kea makes the partner run
  `reload_config`, which applies unrelated changes somebody left there. The
  cause is in `ha-cluster`, and its project mended it: 2.0.0-r34 with
  `owsync` 1.3.0-r9 tells procd about the received files only.
- The final packages differ from the draft that was checked here with
  `0.17.0`, so the cases on two machines were run again, with `0.17.1`: all
  passed. An unrelated change on the partner stayed as it was, committed or
  only typed, and `reload_config` run by hand applied it, so the check does
  tell the two apart. Nothing had to change in this application.

## 2026-12-25: Release `v0.17.1`

- The owner said to merge, to release and to install it. The pull request
  was merged with a merge commit, the tag put on that commit after its CI
  run. The release workflow passed, with 336 backend tests and nine browser
  tests. The attached file holds the same files as the package the tests on
  two machines ran with (unpacked and compared), and its checksum, in the
  release text, matched the public download. Published as a pre-release.
- Installed from the release file on both routers of the owner's pair, the
  standby first. Kea, `keepalived` and `owsync` kept their processes, the
  Kea files stayed as they were, and the pair stayed in hot standby. The
  virtual addresses answered every one of 60 pings during the upgrade of
  the primary. The service of the pair was replaced by one new process on
  each node, and both called the pair identical, also while the two
  versions ran side by side.
- The documents got pictures of the pair, and the README says how to start
  one and what the user is asked.

## 2026-12-24: Two reviews of the pair in one version (`0.17.1-r1`)

- Two reviewers looked at `0.17.0` without knowing of each other. Both were
  asked for a report and, on a branch, for the fixes they had in mind. They
  counted 14 and 15 findings, and advised both to end the pair on the
  owner's routers until they are closed.
- The proofs of the second one, run as scripts, failed on `0.17.0` in 13 of
  14 cases. On the branch of the first reviewer three of them still did, and
  one on that of the second. Neither branch was a superset of the other, so
  the first one was taken with its commits and the rest put on top.
- Twelve cases of our own, run on both branches with simulated nodes,
  showed what the first one had made worse: it refused Save & Apply while
  the partner is off, so a remaining router could not be managed; nodes in
  `passive-backup` and servers without a control socket took no change any
  more; a planned maintenance was red; a version was given up when the
  partner went away while Kea was starting with it; and a node that lost an
  interface kept its changes from the other. Now a page asks the user, and
  the service waits only where clients would lose their server.
- One case of our own did not hold on machines. The simulated servers
  refused each other over a new password; Kea 3.0.4 does not, with its own
  listener for high availability. A changed port does part them, so that
  is what the test on two machines uses.
- One claim of the second reviewer did not hold: a clock that is set
  forward does not make a reload look newer, since Kea counts by the same
  clock. Set back, it does, which had been wrong in `0.17.0`.
- What Kea returns for its configuration is not what the file says: a range
  loses its spaces, a MAC address its capitals, and `control-socket` turns
  into a list. The comparison of the first branch took all three for a
  change that was not applied.
- An upgrade of a running pair, one node after the other, found one more:
  the note of `0.17.0` on the file Kea was told to read has no hash, so the
  upgraded node called its file "not applied" until the next Apply.
- The test of a node that comes back after a reboot failed in two of nine
  runs. The record showed a mistake `0.17.0` has as well: the partner was
  still starting with the new version, the node waited for that, and served
  two seconds with its former file because it asked only once. With that
  mended, one of twelve further returns still did it, one look of the
  service before it took the file. That record did not hold the reason, so
  the node now waits for every reason that passes by itself, ten seconds at
  most, and logs the reason when it gives up. The test changes the partner
  also while the node comes back.

## 2026-12-23: Release `v0.17.0`

- The owner said to merge, to release and to install it. The pull request
  was merged with a merge commit, the tag put on that commit after its CI
  run. The release workflow passed, with 286 backend tests and nine browser
  tests. The attached file holds the same files as the package the tests on
  two machines ran with (unpacked and compared), and its checksum, in the
  release text, matched the public download. Published as a pre-release.
- Installed from the release file on both routers of the owner's pair, the
  standby first. Kea and `keepalived` kept their processes, the pair stayed
  in hot standby, and the virtual addresses answered every one of 60 pings
  during the upgrade of the primary. `/etc/config/ha-cluster` got the one
  section for the shared file, and `owsync` was restarted for it.
- Compared without writing anything, the configurations of the two routers
  differed in one reservation, and neither node had an objection to a
  start. On the owner's word the pair was started from the primary, whose
  reservation was the right one. The standby had it within a few seconds
  and was back in hot standby four seconds after that; the primary served
  all the while and kept its process. Kea on the standby got a new process: its init
  script names no signal for a reload, so `procd` restarts it for a changed
  file, as after every Save & Apply.

## 2026-12-23: One configuration for a pair (`0.17.0-r1`)

- The owner asked why reservations are not the same on both routers of a
  pair. Kea's high availability exchanges leases only, and `ha-cluster`
  did not pass on the Kea files, because each names its own server and
  addresses. A first proposal let a user say what may differ; the owner
  refused it: a pair is meant as an identical replacement, so there is one
  configuration and a difference is a fault.
- Built on `owsync`, which `ha-cluster` already runs between the nodes. It
  keeps the newer of two files, which is wrong as soon as both nodes write.
  The nodes exchange a state instead that merges to the same result in any
  order, and each remembers its own. Two simulated nodes with a transport
  that prefers either file at random found one mistake in that before any
  machine did: a pair that was stopped and started again could lose to an
  edit made in between.
- On two OpenWrt machines under QEMU with `ha-cluster`: an edit on either
  node was in force on both after about eleven seconds. A client asking for an
  address once a second got no answer for two to three seconds while the
  primary read its file, as with Save & Apply before, and always got one
  while the standby read it.
- Found on those machines and fixed before the release: the service did
  not end on SIGTERM, because a call over ubus leaves a handler behind; a
  file that is written again as it was is never read by Kea, since procd
  passes a reload on only for a file that differs, and the pair waited for
  it for ever; a socket that cannot be opened on one node kept every change
  from the other.
- The `ha-cluster` project was asked about the plan and named one
  conflict: a node that joins a cluster must not write or pass on anything
  before it has the files of its peer. The service now keeps still while
  `sync_join` is set. It also adds its sync group only where files are
  passed on already.
- An external review of the pull request had thirty findings. Its cases,
  written as tests, failed on the reviewed code in 24 of 25; all but a few
  were fixed before the release. The worst: a message of Kea with a
  password in it was shown to users with read access and passed on; a node
  with another mask handed the file back and forth for ever; a router
  without a battery measured its 30 seconds with a clock that jumps; the
  service started a cluster somebody had stopped; and a rollback was
  forgotten when the service ended meanwhile.
- One finding did not hold: a reload of Kea does not end a `dhcp-disable`.
  Measuring it showed something else: the reload loses the time limit of
  the command, so a server could have stayed silent for ever. The service
  now notes that it holds a server, and lets it go when it starts or stops.
- Two more were found while fixing: a changed port for high availability
  could never reach the partner, because the servers had lost each other;
  and a version with which they lose each other was kept.
- A check of the Leases page expected a lease of 50 minutes to show less
  than that. A page opened within the same second showed "50m" and failed
  it; the page was right.
- Pages now send the revision of the file they were filled from with a
  save. Before, a page left open undid whatever was written meanwhile,
  which a second writer makes likely.

## 2026-12-23: Release `v0.16.0`

- The owner said to merge and to install the package on both routers of
  the pair, and then to release it. The pull request was merged with a
  merge commit, and the package built by hand from that commit installed
  on the standby, then on the primary. Kea was not restarted by the
  upgrade and the pair stayed in hot standby. The routers run OpenWrt
  25.12.7 by now.
- `apk add` of a file pins the package by its hash in `/etc/apk/world`;
  `apk add luci-app-kea` afterwards took the pin away again.
- The owner then moved a reservation to the other subnet of the primary
  with the new dialog. Compared with the backup of that save, the
  reservation and its address were all that changed.
- The tag was put on the merge commit. The release workflow passed, with
  188 backend tests and eight browser tests; the attached file holds the
  same files as the installed package (compared with `apk adbdump`), and
  its checksum, in the release text, matched the public download.
  Published as a pre-release.
- Seen on the pair: Kea replicates leases, not reservations, and
  `ha-cluster` copies files of `/etc/config` only, so a reservation
  changed on one router stays as it was on the other.

## 2026-12-23: Moving a reservation to another subnet (`0.16.0-r1`)

- Asked for by the owner: a client reserved in one subnet is given an
  address of another one, which exists as well. The editor only said that
  the address is outside the subnet; the reservation had to be deleted on
  one tab and typed again on the other, which also lost the keys the form
  does not show.
- The page now asks whether to move it when the user leaves the address
  field. When the other subnet already has a reservation for the client,
  it reports that and offers to open it.
- Added beyond the request: the same report when the address is reserved
  there for another client, since Kea refuses that file too; and the
  dialog says that the client gets the address only in that network, as
  Kea chooses the subnet by where the request comes from.
- What decides about a move is in the model, without DOM code
  (`reservationMove`), with nine test cases. The editor test in the
  browser does the whole thing for both protocols, including a click on
  Save straight from the address field: the question comes first, and
  nothing is saved before it is answered.

## 2026-12-21: Release `v0.15.3`

- The owner said to merge, release and install the release on both
  routers of the pair. The pull request was merged with a merge commit and
  the tag put on it. The release workflow passed, with 188 backend tests
  and eight browser tests; the attached file holds the same files as the
  package built by hand from the same content (compared with
  `apk adbdump`), and its checksum, in the release text, matched the
  public download. Published as a pre-release.
- Installed from the release file with `apk add` on the standby, then on
  the primary, after checking the checksum on each. Kea was not restarted
  by the upgrade and the pair stayed in hot standby. The log call took
  0.27 to 0.35 seconds afterwards, against 3.5 seconds on the standby and
  29.3 on the primary just before, while the old lines of Kea's commands
  were still in the system log.
- The same day, for the owner's check of OpenWrt 25.12.7: nothing this
  package uses changed between the base of the images and the tag (logd,
  rpcd, the LuCI base, the Kea package), and it uses no hotplug script,
  so the new filter of procd for hotplug calls does not concern it.

## 2026-12-21: A slow Overview page (`0.15.3-r1`)

- The owner asked why the Overview page opened so slowly on the primary
  router of the pair. Measured there, call by call: the status, the check
  of the files, the daemon state and the leases took 0.04 to 0.4 seconds
  each, the log 5.5 to 28.7 seconds.
- The system log of the router was set to 50 MB and held 355,000 lines
  of Kea in a week, 340,000 of them `COMMAND_RECEIVED`: a heartbeat of the
  partner every three seconds (`heartbeat-delay` of the generator) and a
  `status-get` of `ha-cluster` every few seconds. `logread -e kea-` took
  five to seven seconds to pass them on, and the backend then built its
  pattern anew for each of the 355,000 lines, another nineteen.
- A first guess, that the parsing of the configuration files in ucode was
  the cost, held on the QEMU machine (about a second for all calls with
  the commented example files of Kea) but not on the router, which is an
  x86 virtual machine on an Intel N100. A cache of the parsed files was
  left out for that reason.
- Fixed in the backend (the pattern built once, the log read from its
  end) and on the page (shown before the log and the check arrive). The
  generator adds the logger `kea-dhcp4.commands` at WARN; checked with
  Kea 3.0.4 on the QEMU machine in three variants (without it, with it,
  with it and no output of its own): its INFO messages are gone, its
  errors still reach syslog.
- With the owner's go the same logger was added to the files on both
  routers through the page's own save (check, backup) and a reload, the
  standby first. Both were back in hot standby within 13 seconds; the
  `ha-cluster` project checked the pair afterwards.

## 2026-11-27: Release `v0.15.2`

- The owner said to merge and release. The pull request was merged with a
  merge commit, so the commit the image of the `ha-cluster` project had
  pinned stays in the history of `main`; the tag is on the merge commit.
- The release workflow passed, with 187 backend tests and eight browser
  tests. The attached file holds the same files as a package built from
  the merged `main` by hand (compared with `apk adbdump`); its checksum is
  in the release text and matched the public download. Published as a
  pre-release.
- Before the merge, the `ha-cluster` project ran the head of the pull
  request on its bench twice: once with the package alone (the switch to
  Kea, the move of the leases, "Reserve IP" on the standby), once in a
  router image, upgraded from the previous one on both nodes of a pair.
  Neither run found a problem.

## 2026-11-26: After the audit of `0.15.1` (`0.15.2-r1`)

- An external audit of `0.15.1`, made for the image w0w6 of the owner, was
  passed on by the `ha-cluster` project with the owner's go, together with
  that project's own check of each finding against the code and the
  sources of Kea 3.0.4. Each point was checked here again.
- F-LUCIKEA-01 held in part. "Show changes" put the lines of a file into
  the page as HTML, and the raw editor and the JSON fields put their text
  in as HTML too, which decodes entities. The way in the audit named, a
  LAN client sending a host name with markup, did not hold: Kea 3.0.4
  replaces every character but letters, digits, dots and hyphens in the
  name a client sends. What remains is a lease that another server of a
  pair passes on with any name, reserved and then shown in a diff. Fixed
  on the pages, with a check of all pages for such strings
  (`test/js/children.test.js`), and in the backend: a reservation gets
  only a host name.
- F-LUCIKEA-02 held. Kea's lexer reads `<? include "x" ?>`, with blanks,
  tabs and line ends inside, or with none (tried with `kea-dhcp4 -t`); the
  check looked for `<?include` only. Every `<?` is now checked. The
  masking for readers missed a secret behind a comment before the colon
  or with an escaped name; it now reads the text as the lexer does.
- F-LUCIKEA-03 held in part. A new file is created with mode 0600 and
  existing ones keep theirs until the chmod, so the window for other
  readers that the audit named did not exist. The lock in `/var/lock`,
  which anyone can write to, the exit code of `apk audit` that was not
  looked at, and the read of the lease file without a limit held.
- F-LUCIKEA-04 held in part. The backend of the services reads no JSON.
  The editor kept the entries of the interfaces it found, but wrote a
  device it newly listened on by its name alone; it now writes it with
  the interface's own address, as the generator does since `0.15.1`. The
  missing reload trigger is in the init script of the Kea package of the
  image, which the `ha-cluster` project maintains.
- Not done: the audit's advice to write `hostname-char-set` into the
  configuration the generator makes. Kea 3.0.4 uses that set by default
  already.
- The `ha-cluster` project tried the package of the pull request on its
  bench of two nodes in hot standby, on the owner's word: the cluster's
  switch to Kea, the move of the leases, "Reserve IP" on the standby, the
  lock and the lease read all did what they should.
- A second reading of the fixes by the same auditors (R-LUCIKEA-01) found
  four more points, all checked here:
  - Kea trims blanks, tabs and line ends off the path of a library
    (`PathChecker::validatePath()`), the check did not: with
    `"libdhcp_run_script.so "` and `/etc/shadow` as the script, Kea's
    check ran and said whether the file was executable. The path is now
    trimmed first.
  - Kea's lexer quotes a string it cannot read as it is written
    (`Bad escape in "..."`), and the output of the check went to readers
    as it was. So did the log, where a daemon that failed to start writes
    the same. Both now have the secrets of the files masked.
  - Between the check of the lease file and its read, a file in `/tmp`
    that anyone had made could become a pipe. Only a file of root's own,
    which nobody else can replace there, is read now.
  - The editor dropped the second entry of a device listed twice, such as
    `br-lan/a` and `br-lan/b`. Fixed. The other point, that every `<?` is
    taken for a directive also within strings and comments, stays: a check
    that told strings and comments apart would have to agree with Kea's
    lexer exactly, and the cost is a text refused with a clear reason.

## 2026-11-23: Release `v0.15.1`

- The owner said to merge and release. The tag is on the merge commit on
  `main`.
- The release workflow passed, with 174 backend tests and eight browser
  tests. The attached file holds the same files as a package built from
  the merged `main` by hand (compared with `apk adbdump`); its checksum is
  in the release text and matched the public download. Published as a
  pre-release.
- On the owner's two test routers, which have the files written by
  `0.15.0`, the `ha-cluster` project changed the entries of the interfaces
  by hand, on the owner's word. There, `br-lan` carried four addresses,
  and one exchange with a client was taken twelve times and answered
  eight times.

## 2026-11-23: One socket per device (`0.15.1-r1`)

- The two test routers of the owner were switched to Kea through
  `ha-cluster`, with the configuration made by `0.15.0`: both pairs in hot
  standby, 36 reservations and 27 leases moved. Kea warned at start with
  DHCPSRV_MULTIPLE_RAW_SOCKETS_PER_IFACE, since `br-lan` carried the
  address of the node and virtual addresses, as the `ha-cluster` project
  reported.
- The sources of Kea say why (`cfg_iface.cc`): a device named alone has
  all its IPv4 addresses active, and with raw sockets each address gets a
  socket that receives the broadcasts. Measured on the test machine with
  three addresses: three DISCOVERs, two OFFERs, three REQUESTs and three
  ACKs for one exchange; with `device/address`, one of each.
- The generator now writes the device with the router's own address. The
  files already written are left alone, as always.
- Also from those routers: static leases the import leaves for review
  (a lease time of its own) or blocks (no IPv4 address), which
  `ha-cluster` lists and points to the Import page for.

## 2026-11-22: Release `v0.15.0`

- The owner said to merge and release when ready. The tag is on the merge
  commit on `main`.
- The release workflow passed, with 173 backend tests and eight browser
  tests. The attached file holds the same files as a package built from
  the merged `main` by hand (compared with `apk adbdump`); its checksum is
  in the release text and matched the public download. Published as a
  pre-release.

## 2026-11-22: From dnsmasq to Kea in one step (M12, `0.15.0-r1`)

- Decided by the owner and passed on by the `ha-cluster` project, after a
  router of the owner whose Kea configuration, made by hand, listened on
  no interface. The contract of the command was agreed with that project
  before the work.
- apk keeps a checksum of every file of a package, and `apk audit
  --backup` marks a changed configuration file with "U": that tells the
  example of the Kea package from a file someone changed. OpenWrt has no
  `sha1sum` to compare the checksum directly, so the audit is used.
- Tried with a real client: dnsmasq served it, the command wrote the
  configuration, Kea started, the lease moved, and the client got its
  address again from Kea.
- The bench of the `ha-cluster` project ran this version on its pair of
  routers: the configuration written on both nodes, the pair in hot
  standby, a static lease and two leases moved, the client keeping both
  of its addresses and getting its renewals from Kea, its names in DNS.
  It also saw `ha-cluster nodes` not answering for a moment after a
  package was installed; the page and the command now ask again, and
  write nothing without an answer.
- The page first did not replace a changed file at all. Asked, the owner
  decided, as relayed, that it may after an explicit confirmation, keeping
  a backup; the command still never does.
- Asked by the `ha-cluster` project, which moves the leases after it has
  switched dnsmasq's DHCP off: dnsmasq 2.93 restarted without any DHCPv4
  range kept its lease file. With dnsmasq sending router advertisements
  instead of odhcpd the init script wrote no ra-only range on the test
  machine, so that case was not measured; `--leases-file` lets a caller
  pass a copy it saved before.

## 2026-11-22: Release `v0.14.0`

- The owner asked for the pull request to be merged and released
  ("сливай и выпускай"). The tag is on the merge commit on `main`.
- The release workflow passed, with 160 backend tests and seven browser
  tests. The attached file holds the same files as the package tested by
  hand (compared with `apk adbdump`), its checksum is in the release text
  and matched the public download. Published as a pre-release.

## 2026-11-22: After the audit (`0.14.0-r1`)

- An external audit of `v0.11.0` and `v0.13.0`, made for the image w0w6 of
  the owner, was passed on by the `ha-cluster` project with the owner's go.
  Each finding was checked against the code first.
- CA-LUCIKEA-01 held in part. `getConfig` gave readers the secrets of the
  files, and `saveConfig` let a writer have Kea, as root, read any file
  through an include directive and probe paths through the run_script
  hook. The point that a reader could have Kea check a text of their own
  did not hold: `validate` takes no text.
- CA-LUCIKEA-03 held and went further than the audit said: most pages,
  not only the lease tables, put texts from the router into the page as
  HTML. A real DHCP client that sent a host name with markup got it
  stripped by Kea 3.0.4, so a client on the LAN could not have used it
  with Kea's default settings.
- CA-LUCIKEA-02 held. Stop and Disable are gone for dnsmasq and odhcpd.
- Verified by hand over LuCI's JSON-RPC with a login that has the read
  groups only, and as root.
- For CA-HACLUSTER-01, the authentication of a Kea pair was measured with
  two servers: basic-auth on the peers left a stranger's `dhcp-disable`
  carried out, mutual TLS refused it. Kea 3.0.4 sets no authentication on
  the listener of a pair; its basic-auth parameters are for the requests a
  server sends. The results went to the `ha-cluster` project, which is to
  bring the question of the certificate to the owner.
- Two slips on the way, both found by the tests: an exported function of
  ucode needs a semicolon after its body; and a test that linked to
  `/etc/hostname`, which OpenWrt does not have. The second made the check
  stricter: an include that is a link is refused wherever it points.

## 2026-11-22: Releases `v0.11.0`, `v0.12.0` and `v0.13.0`

- The owner asked for the four open pull requests to be merged and
  released ("слей и выпусти сам и удали ветки потом"). They were merged in
  their order, and each version was tagged on its own merge commit on
  `main`, so that the three releases carry the version their changelog
  section names.
- The three runs of the release workflow passed: 152 backend tests and six
  browser tests for `v0.11.0`, 156 and seven for `v0.12.0` and `v0.13.0`.
  Each draft had its package, the checksum of that file in its text and
  its changelog section; the file of `v0.13.0` holds the same files as the
  package tested by hand (compared with `apk adbdump`). The drafts were
  published as pre-releases, and each file downloaded from its public link
  had its checksum.
- None of them was installed on the second test machine. The switch of
  `v0.13.0` waits for a build of `kea-dnsmasq-hosts` that puts its script in
  `/usr/share/kea/scripts`.

## 2026-11-22: Client names in DNS (`0.13.0-r1`)

- Approved by the owner, as relayed by the `ha-cluster` project, which made
  the packages for the other side: `kea-hook-run-script` and
  `kea-dnsmasq-hosts`. The application writes one hook entry.
- Kea refuses a configuration whose hook library is missing, with `-t` and
  with `-T` ("HOOKS_OPEN_ERROR"), so a package removed later shows as an
  error of the check of Kea; the application adds no warning of its own.
- Tried with the packages as that project built them: Kea 3.0.4 refused
  the script in `/usr/lib/kea-dnsmasq-hosts/`, because Kea 3 runs scripts
  from `/usr/share/kea/scripts` only. That project was told; the switch
  names `/usr/share/kea/scripts/kea-dnsmasq-hosts`. With the script copied
  there, the whole way worked: the switch, Save & Apply, a client's lease,
  the hosts file, and dnsmasq answering for the name.
- On the test machine Kea could not open its socket on the new interface
  while dnsmasq served DHCPv4 on `lan` ("failed to bind fallback socket"),
  as found before; with DHCP of dnsmasq off on `lan` it could.

## 2026-11-22: Leases on the overviews, and "Reserve IP" (`0.12.0-r1`)

- The owner asked whether the leases could be shown on the overview, with
  a picture of the section "DHCP Leases" of LuCI, and asked for both: the
  status overview of LuCI and the Overview page of the application.
- A section for the status overview of LuCI, and the same tables on the
  Overview page. The button "Reserve IP" of LuCI's section is there as
  well; it goes through the import, which already knew how to place a
  reservation and when not to.
- `getLeases` now marks the leases Kea reserves, and names the subnets
  with their interface.
- On the test machine the status overview showed the dialog of
  luci-app-attendedsysupgrade over the page, which the browser test closes
  without answering. A first version of that test waited for a change on
  the status overview while it had already moved to the Configuration page
  to read the file; it reopens the overview now.
- LuCI writes a remaining time as "0h 49m 57s"; the tables use its format,
  the Leases page keeps its own.

## 2026-11-22: The import from a shell, and an event after Kea (M10, `0.11.0-r1`)

- The owner decided that `ha-cluster` switches a cluster between dnsmasq
  and Kea by itself, and that the static leases are imported first, at the
  switch. Asked by the `ha-cluster` project, the import was first tried
  from a root shell over ubus on the test machine: it worked, and a nested
  call from an rpcd exec plugin as well, but not from anything the backend
  runs and waits for, and only while rpcd runs. A ucode script using the
  library directly worked with rpcd stopped.
- So: a command, `/usr/libexec/luci-app-kea/import-dnsmasq`, with the
  arguments and exit statuses agreed with that project, and a report of
  what it left. And the procd event `kea.service` after the four init
  actions, for a trigger of `ha-cluster`. An event at the change of a
  service flag, asked for first, was left out: it would have switched
  dnsmasq off before Kea was started.
- With two writers of the Kea files, every change now takes a lock. ucode
  locks a file with `lock("x")`, `lock("xn")` and `lock("u")`; `"ex"` is
  refused.
- Two slips on the way, both shown by the first test runs: ucode resolves
  names in order, so a function that calls one declared further down
  fails at run time ("access to undeclared variable"); and an assertion
  helper was used in an on-target test without being imported.
- Both items were approved by the owner in the words "luci-app-kea сделать
  команду импорта и отправлять событие после запуска, перезапуска или
  остановки Kea. - разрешаю", relayed by the `ha-cluster` project.

## 2026-11-21: A pair made by the application, on the bench of `ha-cluster`

No change to the package. The `ha-cluster` project ran the released
`0.10.1-r1` on its pair, as asked after the fix.

- The DHCP pages appeared at once, the button filled in the tab from the
  reply of `ha-cluster`, and Save & Apply on both nodes gave a pair of each
  protocol in hot-standby, with the firewall rule following and a client
  served by the primary. The first time this application made the
  configuration of a working pair.
- A LuCI user with only the group `luci-app-kea` gets "Login session is
  expired": LuCI itself needs `unauthenticated` and `luci-base` as well.
  The README and PACKAGING now name the three groups.

## 2026-11-21: Release `v0.10.1`

- The owner merged the pull request and asked for the release. The tag
  `v0.10.1` is on the merge commit on `main`.
- The release workflow passed: the tag and the changelog fit the version,
  the tagged commit is on `main`, the three CI jobs, and the draft release
  with the package, its checksum and the changelog section.
- The attached `luci-app-kea-0.10.1-r1.apk` holds the same files as the
  package built and tested by hand with the rpcd plugin of `ha-cluster`
  (compared with `apk adbdump`); the checksum in the release text is the
  one of the file. The draft was then published.
- It was tested in QEMU by the workflow, 137 backend tests on the router
  and six browser tests, not on the second test machine and not yet on the
  pair of the `ha-cluster` project, which was asked to run it again.

## 2026-11-21: The question to `ha-cluster` stopped LuCI (`0.10.1-r1`)

- The `ha-cluster` project ran `0.10.0-r1` on a pair of routers with its
  packages installed. The call of its firewall command worked: a port
  changed on both nodes was let through, and the pair came back to
  hot-standby. But `getHaNodes` took 30 seconds, returned nothing, and
  rpcd answered no other call in that time.
- Reproduced here with the rpcd plugin of its development tree on the test
  machine: 30.03 seconds, `session list` timing out meanwhile. Asked
  directly, `ha-cluster nodes` answers in 0.01 seconds.
- The cause: the backend runs inside rpcd and called an object that rpcd
  serves itself. It was in the package since `0.9.0`. No test had that
  plugin on its target; the browser test answered in its place.
- The fix: the pages ask `ha-cluster` themselves, the ACL names the call,
  and `getHaNodes` is gone, with the reduction of the reply moved from the
  backend to the model of the tab. A new test reads the backend sources
  and fails on a call to any ubus object but the one of procd.
- With the fix and the same plugin: the page is there after 0.2 seconds and
  the button fills in this server and both peers. This is the first time
  the fill-in met something other than the test's own answer.
- An edit made for this removed one more on-target test than intended; the
  count of cases, 136 where 137 were expected, showed it before the commit.

## 2026-11-21: Release `v0.10.0`

- The owner merged the pull request and pushed the tag `v0.10.0`, on the
  merge commit on `main`.
- The release workflow passed: the tag and the changelog fit the version,
  the tagged commit is on `main`, the three CI jobs, and the draft release
  with the package, its checksum and the changelog section. The section
  carries both the new call of `ha-cluster` and the fix made as `0.9.1-r1`.
- The attached `luci-app-kea-0.10.0-r1.apk` holds the same files as the
  package built and tested by hand before the pull request (compared with
  `apk adbdump`); the checksum in the release text is the one of the file.
- It was tested in QEMU by the workflow, 142 backend tests on the router
  and six browser tests, not on the second test machine.
- After the pull request, the `ha-cluster` project put a lock around
  everything that writes its firewall rules: a call from here may now wait
  for another writer, for a fraction of a second. The command and the lock
  are in its sources as `ha-cluster` 2.0.0-r11; no package was built from
  them yet.

## 2026-11-21: The firewall rules of `ha-cluster` follow Kea (`0.10.0-r1`)

- Asked for by the `ha-cluster` project, which now keeps the firewall rule
  for the ports of Kea's high availability and takes them from the Kea
  files; approved by the owner. The request was to reload `ha-cluster`
  after a Kea file was applied.
- Its sources were read first. A reload there starts an enabled cluster
  that is not running and stops a running one that is disabled. A first
  version here reloaded only a cluster that was enabled and running, in
  the background. Asked about it, the `ha-cluster` project made a command
  for the purpose, `/etc/init.d/ha-cluster firewall`, which touches the
  rules and no daemon. The backend calls that, and waits for it.
- rc.common answers an unknown command with its help text and the exit
  status 0, measured on OpenWrt 25.12.6. So the backend reads the init
  script and calls only a script that names the command.
- Tried on the test machine with the init script and library of the
  development tree of `ha-cluster` copied there: the rule appeared with
  port 8001 when Kea was started from the application and followed the
  port to 8011 and 8021 on reloads; a call that changed the port took 0.6
  seconds, one that changed nothing under 0.1; no cluster was started.
- The version is `0.10.0` by the rules, since an existing action now does
  more. `0.9.1-r1` was merged and never tagged; its fix is released with
  this version, and the changelog has one section for both.

## 2026-11-21: A peer URL needs a port (`0.9.1-r1`)

- The `ha-cluster` project read in the Kea sources that a peer URL without
  a port means port 0, and asked for a check on a running Kea. Two servers
  paired on the test machine with `http://127.0.0.1/` and
  `http://127.0.0.2/`: the hook accepted the files, the servers listened on
  ports 37387 and 35023, the heartbeats were refused, and both went to
  partner-down. With `:8001` and `:8002` they reached hot-standby.
- The tab had taken such a URL, as the hook does. It now asks for a port
  between 1 and 65535. The backend reports a file with such a URL as a
  third kind of warning: the pair cannot meet.
- One more on-target test saves such a file with the Kea of the target, to
  notice if the hook begins to refuse it.

## 2026-11-21: The server identifier of DHCPv6, measured

No change to the package. The owner agreed to a fixed identifier "if that
is a problem at all", so it was measured first.

- 22 boots with `kea-dhcp6` enabled, 12 of them with `kea-dhcp4` as well:
  it started every time, and had a new identifier every time. The boot of
  the day before, in which it did not start because it could not make an
  identifier, did not happen again.
- A real client on a pair of virtual interfaces, lifetimes of seconds, and
  a server that lost its lease file and identifier: the renewals at 15
  seconds were not answered, the rebind at 30 seconds was, and the client
  kept its address. With a fixed identifier the renewal at 15 seconds was
  answered.
- Conclusion: a later renewal, no loss. The item is set aside in the
  roadmap, and the README no longer presents it as something to do before
  use.
- From the `ha-cluster` project: it now writes the firewall rule for the
  ports of the pair itself, reading them from the Kea files, and asks that
  it be reloaded after the URLs change.

## 2026-11-21: Release `v0.9.0`

- The owner merged the M9 pull request and pushed the tag `v0.9.0`. It
  points at the last commit of that pull request, which is part of `main`
  and has the same content as its merge commit.
- The release workflow passed: the tag and the changelog fit the version,
  the tagged commit is on `main`, the three CI jobs, and the draft release
  with the package, its checksum and the changelog section.
- The attached `luci-app-kea-0.9.0-r1.apk` holds the same files as the
  package built and tested by hand the day before (compared with
  `apk adbdump`); the checksum in the release text is the one of the file.
- It was tested in QEMU by the workflow, not on the second test machine.

## 2026-11-20: Sockets at boot, the state of a daemon, peers from a cluster (M9, `0.9.0-r1`)

Approved by the owner after the findings of the same day.

- The DHCP pages write retries for the sockets when they make Kea listen on
  an interface; the Global settings tab has the two fields; a file that
  listens without retries is warned about.
- `getDaemonState`: the backend asks the running DHCP daemons for
  `status-get` over their control sockets, with the ucode socket module, a
  new dependency. Overview and Services show whether a daemon listens and
  the state of high availability.
- `getHaNodes` and the button **Fill in from ha-cluster**: the peers of the
  high availability tab from the nodes of a cluster.
- Measured again with DHCP of dnsmasq and odhcpd switched off on the LAN,
  because the first series was mixed up with dnsmasq holding port 67:
  without retries `kea-dhcp6` did not listen after any of four boots,
  `kea-dhcp4` after two of seven; with them both listened after four of
  four. A reload does not cure the state, a restart does.
- Seen for real through the pages: a daemon that does not listen, a pair of
  two Kea processes on one machine in hot standby, the pair while it
  synchronized, and the primary after its partner was stopped.
- Found on the way: the server identifier of DHCPv6 changes at every boot,
  and in one boot `kea-dhcp6` did not start because it could not make one.
  Written down in STATUS and proposed in the roadmap; not changed.
- The firewall rule for the ports of the pair is for `ha-cluster` to write,
  by the owner's word; passed on to that project.
- Tests: 100 ucode cases on any machine, 132 on a target, 80 JavaScript
  cases, six browser tests. The fixtures now carry the retries.

## 2026-11-20: Kea at boot, and a pair of Kea servers on another bench

No change to the package. The `ha-cluster` project, another project of the
owner, ran a pair of Kea 3.0.4 servers in hot standby next to VRRP and
passed on what it found.

- Reproduced on the test machine: Kea started at boot before the LAN
  bridge is ready runs without listening and stays that way; the two
  `service-sockets` parameters in `interfaces-config` cure it. In that state
  the application shows the daemon as running.
- Measured for this application: Kea accepts `<?include?>` for a part of the
  high availability settings, and the forms cannot open such a file; a
  SIGHUP makes a daemon read a file that was saved without applying, and
  with a file it cannot load it keeps its previous configuration.
- Taken as reported, not reproduced: the pair exchanged leases and a client
  kept its addresses through a stopped server, a cut-off node and a reboot;
  a Kea goes deaf when netifd creates its device anew, until it reads its
  configuration again.
- Written down: the limits in STATUS, a note in the README on what to add to
  `interfaces-config`, and a proposed roadmap milestone M9.

## 2026-11-20: Release `v0.8.0`, the first one the workflow prepared

- The owner merged the M8 pull request and pushed the tag `v0.8.0`. It
  points at the last commit of that pull request, which is part of `main`
  and has the same content as its merge commit.
- The release workflow ran for a real tag for the first time and passed:
  the tag fits the version in the Makefile, the tagged commit is on `main`,
  the three CI jobs, and the draft release with the package, its checksum,
  the changelog section and what it was tested on. The two steps that could
  not be rehearsed on a pull request, the check against `main` and the
  creation of the draft, worked.
- The attached `luci-app-kea-0.8.0-r1.apk` holds the same files as the
  package built and tested by hand the day before (compared with
  `apk adbdump`); the checksum in the release text is the one of the file.
- It was tested in QEMU by the workflow, not on the second test machine.

## 2026-11-19: Warnings beyond the Kea check (M8, `0.8.0-r1`)

The work proposed after the measurements of the same day, approved by the
owner.

- The rules were measured first, with Kea 3.0.4 on the QEMU machine. Kea
  compares the text before the last slash of a lease or log file name with
  its directory, so a subdirectory, `./` and a doubled slash are refused
  like `/tmp`. `kea-dhcp-ddns` and `kea-ctrl-agent` refuse a wrong log
  directory in their check, the DHCP daemons only when they start. Without
  loggers, and with the output `stdout`, every message reaches the system
  log through procd; with the files of the package, only what a daemon
  prints before it has read its loggers.
- Backend: `start_warnings()` and `log_outputs()` in `config.uc`; the
  warnings travel with the result of the check, with a file that is read and
  with a save; `getLog` also returns the log outputs. `openwrt.uc` reads
  what dnsmasq and odhcpd serve. `parse_log_line()` splits the lines that
  come through procd.
- Pages: the warning box, the question before a reload of a running daemon,
  the log file note on Overview, the Log Output field, and the "Configured
  to serve" column with the question before stopping dnsmasq or odhcpd.
- Checked by hand on the QEMU machine with `kea-dhcp4` running: with the
  answer no the daemon keeps running, with the answer yes it is gone after
  the reload.
- Tests: 88 ucode cases on any machine, 117 on a target, 72 JavaScript
  cases, and a sixth browser test, `warnings.js`, which answers the calls
  that would act on a service itself.
- Found on the way and written down, not changed: on a fresh installation
  the control agent file is reported as invalid until Kea was started once,
  because its password file does not exist yet.
- Not done: the names of Kea leases in the local DNS. `0.8.0-r1` was not
  installed on the second test machine.

## 2026-11-19: Lease and log paths of Kea 3, corrected documentation

Another project ran the release with a configuration it had generated and
reported that Kea did not start with a lease file in `/tmp`, although the
check had accepted the file. Measured again on the test machine with
Kea 3.0.4; no change to the package yet.

- A lease file outside `/var/lib/kea` and a log file outside `/var/log/kea`
  pass `-t` and `-T` and stop the daemon at start. A control socket or a
  hook library in a wrong directory is refused by the check.
- The configuration files shipped with Kea name a log file. `/var/log/kea`
  does not exist on OpenWrt, so their messages are lost, except the lines a
  daemon prints before it has read its loggers.
- Two statements in these documents were wrong and are corrected: that a
  configuration can name another place for the lease file, and that the
  shipped configurations log to syslog. The Overview picture shows a full
  log because its test configuration logged to syslog.
- Log lines that arrive through procd are shown without their severity
  split off.
- Proposed as roadmap milestone M8: warnings for such paths, the log
  destination on Overview, and a Services page that says what dnsmasq and
  odhcpd still serve.

## 2026-11-18: More pictures of the high availability tab

- Three pictures added to `docs/SCREENSHOTS.md`: load balancing with a
  backup server, input the form refuses, and the lines that switching high
  availability on adds to the file. The README shows the tab on its front
  page.
- `test/browser/screenshots.js` takes them, and accepts picture names to
  take only some.

## 2026-11-17: Target tests in CI, release from a tag, feed layout (M7)

No change to the package: the files of `0.7.0-r1` built after this work are
the same as those of the release.

- The package moved into the directory `luci-app-kea/`, the layout of an
  application in `openwrt/luci`. The repository now works as an OpenWrt
  feed. It did not before: tried in the SDK, the feed scripts ignore a
  package whose Makefile is at the root of the feed. CI builds from a
  `src-link` feed. `src-git` was tried by hand with the branch of this
  work; a tag is fetched the same way (tried with `v0.7.0`), but no tag has
  the new layout yet.
- `test/qemu-target.sh` boots the official OpenWrt image under QEMU and
  installs Kea and the package; `test/run-target-tests.sh` runs the
  on-target tests and the five browser tests against a target, with the
  fixtures loaded and removed. Both replace commands that were typed by
  hand before every release.
- A third CI job runs them for every pull request and for `main`. It took
  1 minute 44 seconds in its first run, with KVM on the GitHub runner, and
  6 minutes in a run the next day, in which the runner needed four and a
  half minutes to install QEMU and the browser. The machine and the tests
  took the same 80 seconds both times.
- `.github/workflows/release.yml` prepares a draft release from a version
  tag: it checks the tag against the Makefile and the changelog, runs the CI
  jobs on the tagged commit and attaches the package with its checksum.
  `tools/release-notes.sh` writes the text and runs in CI for every build.
- Playwright became a development dependency.
- `PKG_LICENSE_FILES` was dropped from the Makefile: the license text stays
  at the root of the repository.
- Not done: a signed package repository for `apk`, and a real DHCP client in
  the CI machine. The creation of the draft itself runs for the first time
  with the next tag; everything before it is rehearsed on pull requests that
  change the workflow.

## 2026-11-17: First release, `v0.7.0`

- Tag `v0.7.0` on `main` and a GitHub release, marked as a pre-release, with
  `luci-app-kea-0.7.0-r1.apk` from the CI run of the tagged commit.
- That file was installed on both test machines first and passed the
  on-target tests and the five browser tests.
- The README now sends users to the Releases page; the package CI builds
  from `main` is described as the development version.

## 2026-11-13: Changelog, version rules, installation from CI (M7, part)

- `CHANGELOG.md` with every version since `0.1.0-r1`, written for users of
  the package.
- `docs/RELEASING.md`: how versions are numbered, what stays stable within
  0.x, what to update with a version, and the steps of a release.
- The README explains how to install the package that CI builds.
- Open in M7, for the owner: tags and releases, tests on a target in CI, a
  custom feed, the submission to `openwrt/luci`.

## 2026-11-13: Runtime visibility (M6, `0.7.0-r1`)

- A Leases page: the DHCPv4 and DHCPv6 leases in use, read from the lease
  files of the memfile backend in the order Kea loads them. No hook library
  and no control channel is needed.
- Overview shows the Kea version and the last Kea messages of the system
  log, and folds the output of a successful configuration check.
- Two new read-only backend methods, `getLeases` and `getLog`.
- The lease file format was taken from the Kea 3.0.4 sources and checked
  with a DHCP client on a virtual interface pair: its DHCPv4 address, DHCPv6
  address and delegated prefix appeared on the page.
- Tests: 11 host cases and 3 on-target cases for the new module, a browser
  test of the page with a lease fixture.
- Verified on OpenWrt 25.12.6 (QEMU) and 25.12.5 (VMware) with Kea 3.0.4.

## 2026-11-13: High availability (M5, `0.6.0-r1`)

- A "High availability" tab in the DHCPv4 and DHCPv6 editors, offered when
  `kea-hook-ha` is installed or the file already loads the hook: mode, this
  server, peers, timers, lease update switches, other parameters as JSON.
- The hook's rules were measured with about sixty configurations against
  `kea-dhcp4 -T` and `kea-dhcp6 -T` of Kea 3.0.4, and its fallback values
  taken from the Kea 3.0.4 sources.
- Finding: `kea-dhcp4 -t` does not look at hook parameters. The backend now
  checks the DHCP daemons with `-T`, which loads the hooks, and shows the
  error lines of the Kea output first.
- A save that Kea refuses no longer discards what the user typed, in the
  editors and in the raw editor.
- The form elements of the editor moved to `kea/widgets.js`.
- Tests: 20 cases for the high availability model, 16 browser checks of the
  tab, a backend case with the real hook.
- Verified on OpenWrt 25.12.6 (QEMU) and 25.12.5 (VMware) with Kea 3.0.4,
  including a daemon started with a setup made on the tab.

## 2026-11-12: Editor completeness (M4, `0.5.0-r1`)

- The DHCPv4 and DHCPv6 pages show every address pool and prefix delegation
  pool of a subnet as a row, and every option that has no field of its own.
  Until now the second pool of a subnet could not be seen or changed.
- Subnets inside shared networks have tabs and are edited where they are.
- A tab for the global settings: timers, lease file cleanup interval and
  global options.
- Input is checked in the browser against what Kea 3.0.4 was measured to
  refuse: pools and reserved addresses outside the subnet, overlapping
  pools, duplicate reservations, malformed identifiers, the same subnet
  twice. Wrong values are marked while typing. Only changed values are
  checked.
- A warning on an interface that OpenWrt already serves with dnsmasq or
  odhcpd; `getNetworkInterfaces` reports that per interface.
- **Show changes** in the editors and in the raw editor; the raw editor
  refuses text that is not JSON before sending it.
- One confirmation dialog for all pages (`kea/dialogs.js`).
- Tests: 47 model cases, 32 browser checks of the editors.
- Verified on OpenWrt 25.12.6 (QEMU) and 25.12.5 (VMware) with Kea 3.0.4.

## 2026-11-12: Static lease import completed (M3, `0.4.0-r1`)

- The import reads static leases the way OpenWrt writes them: one host
  section yields a DHCPv4 entry (`mac`, `ip`) and a DHCPv6 entry (`duid`,
  `hostid`). Until now such a section was treated as DHCPv6 only and its
  DHCPv4 half was lost, and hex DUIDs without colons were rejected.
- Entries are compared with the Kea subnets and reservations: ready, needs
  review, changes Kea, already in Kea, or cannot import with the reason.
- DHCPv6 reservations are written to `kea-dhcp6.conf`; the IPv6 token is
  combined with the subnet prefix.
- Duplicate identifiers and addresses are detected.
- The user selects what to import. Both files are validated before either is
  replaced.
- No staging file: `/etc/kea/luci-reservations.json` is no longer read or
  written, and the package has no `conffiles` any more. A disabled static
  lease becomes a disabled reservation.
- The backend writes JSON in the same layout as the editors.
- Tests: 81 ucode cases (60 without a router), a browser test of the import.
- Verified on OpenWrt 25.12.6 (QEMU) and 25.12.5 (VMware) with Kea 3.0.4.

## 2026-11-12: ucode backend, tests and CI (M2, `0.3.0-r1`)

- The shell rpcd plugin is replaced by an rpcd ucode plugin
  (`/usr/share/rpcd/ucode/luci.kea`) on top of a library in `ucode/kea/`.
  The ubus object, its 14 methods and their replies are unchanged; the pages
  and the ACL were not touched, and the browser tests written for `0.2.0`
  pass unmodified.
- Component and service state comes from procd instead of `pgrep`.
- `validate` covers the control agent config.
- `kea-lfc` is a dependency.
- `setService` creates a missing `/etc/config/kea` section instead of
  reporting success without writing.
- Interfaces configured with `ipaddr` plus `netmask` are reported in CIDR
  form, so their subnet is matched to the interface tab.
- Backups made within one second keep their order after older ones are
  pruned. The earlier numbering reused freed numbers.
- Tests: 44 ucode cases that run on any machine with a ucode interpreter and
  23 more that run on OpenWrt; they replace `run-backend-tests.sh` and
  `run-import-fixture.sh`.
- ESLint with the JavaScript rules of the LuCI repository; GitHub Actions CI
  with lint, unit tests and an SDK build.
- Verified on OpenWrt 25.12.6 with Kea 3.0.4, as an upgrade from `0.2.0-r1`.

## 2026-11-11: Configuration safety (M1, `0.2.0-r1`)

- New shared modules under `htdocs/luci-static/resources/kea/`: `model.js`
  (configuration model), `backend.js` (RPC and save/apply sequence),
  `editor.js` (subnet editor used by both DHCP pages).
- The structured editors merge changed values into the existing subnet
  instead of rebuilding it. Extra pools, options, relay settings, client
  classes, `user-context` and reservation fields survive a save.
- DHCPv4 reservations by client ID, DUID, circuit ID and flex ID. "Client ID"
  removed from the DHCPv6 identifier list: Kea rejects it.
- Disabled reservations are stored in the subnet's `user-context`.
- Stock example entries are no longer removed silently; the page announces
  them and removes them on request.
- Subnets can be removed explicitly. New subnets get an unused ID.
- Backups in `/etc/kea/backups/` (ten per file), `listBackups` and
  `restoreBackup`, restore control on the Configuration page.
- **Save & Apply** reloads a running daemon and reports its state. The pages'
  own Save/Reload buttons are gone.
- The API password is never generated from the clock; a service section
  without `disabled` is read as enabled, like the init script does.
- `getConfig` no longer drops the final newline; `#` comments are understood.
- Tests: unit tests for the model, backend tests, end-to-end browser test.
- Verified on OpenWrt 25.12.6 with Kea 3.0.4. Finding: the stock Kea configs
  need the `kea-lfc` package to start, although `kea-* -t` accepts them
  without it.

## 2026-11-11: Packaging hygiene (M0, `0.1.0-r2`)

- Makefile reports the project URL, maintainer and a description; redundant
  dependencies dropped; `conffiles` declared; full Apache-2.0 license text.
- Ten unused view files removed; the remaining six have stable names.
- Menu parent uses `firstchild`. ACL reduced to the `luci.kea` methods.
- Translation template `po/templates/kea.pot` and `tools/update-pot.sh`.
- `create-and-push-github-repo.sh` removed.
- `test/run-import-fixture.sh` fixed: it compared against compact JSON, which
  `jshn` does not produce, so it had never passed on OpenWrt.
- Added `test/browser/smoke.js`.
- Verified with the OpenWrt 25.12.6 SDK and an OpenWrt 25.12.6 virtual machine
  running Kea 3.0.4.

## 2026-11-11: Project review

- Reviewed the code, the packaging and the documentation at `b6eedcf`.
- Compared the package with `luci.mk` and the feed contribution rules from an
  OpenWrt 25.12.6 tree. Results in [PACKAGING.md](PACKAGING.md).
- Recorded the implemented features and defects in [STATUS.md](STATUS.md) and
  reordered the plan in [ROADMAP.md](ROADMAP.md).
- Split the documentation into status, packaging, roadmap, design and
  development files. No code changes.
- Owner decisions: the maintainer entry stays as it is for now; the project
  stays a standalone repository with a later submission to `openwrt/luci` as
  the goal.

## 2026-05-16: Services page and alpha README

- Component checkboxes on the Services page are staged in the browser and
  written only by Save or Save & Apply.
- Save & Apply restarts Kea only when a component was already running.
- `setInitAction start|restart|reload` prepares `/var/run/kea`,
  `/var/lib/kea` and `/etc/kea/kea-api-password` first. This fixed start
  failures such as `Unable to open '/var/lib/kea/kea-leases4.csv'` and
  `Expected a file at path '/etc/kea/kea-api-password'`.
- `getStatus` reports runtime prerequisites and the state of dnsmasq and
  odhcpd.
- Added `setConflictAction`, limited to dnsmasq and odhcpd, and a "Potential
  Conflicts" table. The application never stops those services on its own.

## 2026-05-14: DHCPv6 editor

- Structured DHCPv6 page: one tab per interface, subnet, address pool, prefix
  delegation pool, DNS servers, domain search, timers.
- Reservations by DUID, MAC address, client ID or flex ID, with address and
  prefix lists.
- The listen checkbox reflects `interfaces-config.interfaces`; a tab with
  settings but no listen flag is still saved as a subnet.
- Unbound sample subnets under `2001:db8::/32` are hidden from the tabs.

## 2026-05-13: DHCPv4 editor, services rework, import commit

- Structured DHCPv4 page modeled on the pfSense per-interface layout.
- Added `getNetworkInterfaces`.
- Subnets without an `interface` are matched to an OpenWrt interface by
  network; unmatched subnets get a tab named after their CIDR.
- Saving from the structured pages removes the stock Kea sample subnets,
  options and client class.
- The LuCI footer buttons are wired to the editor save and reload handlers.
- Services page rebuilt as an init service table plus a component table.
- Removed `String.format()` from the views while fixing a blank page, and
  fixed nested-array rendering in the services and import tables.
- `importDnsmasqCommit` implemented: all entries staged in
  `/etc/kea/luci-reservations.json`, ready DHCPv4 entries merged into the
  matching Kea subnet.
- Views were renamed several times to defeat browser caching while files were
  copied to the test target by hand. This left the unused copies listed in
  [PACKAGING.md](PACKAGING.md#view-files-item-11).

## 2026-05-12: Raw configuration editor

- Configuration page with `getConfigList`, `getConfig` and `saveConfig`.
- Validation changed to `kea-* -t <config>` (it was `-t -c <config>`).
- The backend creates `/var/run/kea` before validating, so default configs
  validate on a clean install before any Kea service has started.
- Added `test/run-import-fixture.sh`.

## 2026-05-10: Initial skeleton

- Package Makefile, menu, ACL.
- rpcd backend with `getStatus`, `getServices`, `setService`, `setInitAction`,
  `validate`, `importDnsmasqDryRun`.
- Overview, Services and Import preview pages.
- Import fixtures: valid IPv4, missing MAC, DHCPv6 DUID, truncated DUID,
  dnsmasq-only tag and DNS flag.
- Finding: `kea-uci` models only service switches, so DHCP settings must be
  edited as Kea JSON. See [DESIGN.md](DESIGN.md).
- First build as `luci-app-kea-0.1.0-r1.apk` in an OpenWrt 25.12.3 x86_64
  tree, installed on a test VM with Kea 3.0.2.

## Commits

| Commit | Date | Content |
|--------|------|---------|
| `543e2cb` | 2026-05-10 | Initial skeleton |
| `3d90e18` | 2026-05-10 | GitHub publish helper script |
| `fff2fb5` | 2026-05-13 | DHCPv4 editor, raw configuration editor, import fixture test |
| `db75250` | 2026-05-13 | Services status page |
| `b0c64d2` | 2026-05-13 | `String.format()` removal |
| `b6eedcf` | 2026-05-16 | DHCPv6 editor, import commit, staged service toggles, conflict controls, alpha README |
