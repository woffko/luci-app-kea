"use strict";
"require baseclass";

/*
 * What the backend reports about the nodes of a high availability pair, in
 * words. The nodes stand in for each other and have one configuration, so
 * a difference between them is told as a fault, with its reason and with
 * what helps.
 */

var ITEM_LABELS = {
	dhcp4: "kea-dhcp4",
	dhcp6: "kea-dhcp6",
	dhcp_ddns: "kea-dhcp-ddns",
	ctrl_agent: "kea-ctrl-agent",
	services: _("the list of enabled daemons")
};

/*
 * A problem of one node: %1$s is the node, %2$s what it concerns, %3$s the
 * detail the backend has.
 */
var PROBLEMS = {
	"silent": _("%1$s has said nothing about the shared configuration yet. It needs this version of luci-app-kea, and ha-cluster running on both nodes."),
	"behind": _("%1$s has not taken over the latest change of %2$s yet."),
	"not-applied": _("%2$s: a change is saved on %1$s and not applied there. Apply it on that node, with Unsaved Changes at the top of the page or with Reload on the Services page; the other node takes the change once %1$s runs with it."),
	"author": _("%1$s waits with %2$s until the other node runs with the new configuration."),
	"partner-away": _("%1$s has a newer configuration of %2$s waiting and goes on with the former one, because its partner cannot stand in for it at the moment. It takes the new one when the partner is back."),
	"maintenance": _("%1$s is in maintenance and takes the newer configuration of %2$s when that is over."),
	"unapplied": _("%1$s has a change of %3$s that is saved and not applied. To take the configuration of %2$s would apply it along, so that waits. Apply it on that node, with Unsaved Changes at the top of the page or with Reload on the Services page."),
	"unapplied-invalid": _("%1$s has a file for %3$s that Kea does not accept. To take the configuration of %2$s would have Kea read that file as well, so that waits. Correct the file on that node."),
	"no-status": _("%1$s has a newer configuration of %2$s waiting. Kea there does not answer on its control socket, so it is not known whether the other node can stand in for it. Restart Kea on that node."),
	"starting": _("%1$s has the new configuration, and %2$s is still starting there."),
	"busy": _("%1$s cannot write its file for %2$s at the moment and tries again."),
	"invalid": _("%1$s refused the configuration of %2$s: Kea on that node does not accept it. %3$s"),
	"rollback-failed": _("On %1$s the previous configuration of %2$s could not be restored. Check the backup and the Kea service. The node will retry."),
	"does-not-run": _("On %1$s, %2$s did not come up with the new configuration. The node went back to the former one. %3$s"),
	"no-contact": _("With the new configuration of %2$s, %1$s no longer reached its partner for high availability, although that node is there. It went back to the former one. Look at the peer URLs and at what belongs to them."),
	"disabled": _("On %1$s, %2$s runs and was told not to answer clients (dhcp-disable). Restart Kea on the Services page of that node if nobody did that on purpose."),
	"conflicts-full": _("%1$s is waiting before replacing another edit to %2$s. Review and acknowledge the previous conflicts."),
	"base-lost": _("%1$s lost the previous version of %2$s. Compare the files, end the pair and start it on the node with the configuration to keep."),
	"address-changed": _("The file for %2$s on %1$s is unchanged, but its local addresses have changed. Check the interfaces before sharing this file."),
	"ambiguous-address": _("%1$s has several matching addresses for %2$s. Select the local address in the configuration on that node."),
	"not-running": _("On %1$s, %2$s does not run, so that node cannot stand in for the other one, which takes no change from it either. See the log on the Overview page of that node."),
	"stopped": _("On %1$s, %2$s was stopped, so that node cannot stand in for the other one. Start Kea on the Services page of that node."),
	"switched-off": _("On %1$s, %2$s is switched off while the other node runs it, so that node cannot stand in for the other one."),
	"left": _("luci-app-kea was removed from %1$s, so that node no longer takes part in the pair."),
	"no-answer": _("On %1$s, %2$s does not answer on its control socket, so the other node does not take its configuration."),
	"sockets": _("On %1$s, %2$s could not open all of its sockets, and clients on that interface get no answer from it. %3$s"),
	"not-loaded": _("%2$s on %1$s did not load its file and goes on with the former configuration, so the other node does not take it. %3$s"),
	"not-installed": _("%1$s lacks a package the configuration needs: %3$s."),
	"not-written": _("%1$s could not write its settings for %2$s."),
	"not-a-peer": _("%1$s does not find itself among the servers of the pair (%3$s): no peer URL has an address of that node."),
	"unknown-name": _("This node does not know which server of the pair it is: none of its addresses is in a peer URL, and the name in its file (%3$s) is taken in this pair already. It neither takes nor passes on a change. One of its addresses has to be in the peer URL of this server under High availability, also after a router was replaced. If the name is that of the other node, correct it there."),
	"wrong-name": _("The file of %2$s on %1$s has the name of another server of the pair. By its address this one is %3$s: correct the name of this server under High availability."),
	"foreign-address": _("The configuration of %2$s names an address of %1$s where every node has its own, so that node does not take it. Make the change with the address of the node it is made on."),
	"other-mask": _("%1$s has another network mask than the node the configuration of %2$s comes from: %3$s. Give both nodes the same one."),
	"no-address": _("%1$s has no address of its own for this place where %2$s listens: %3$s."),
	"invalid-here": _("The file of %2$s on %1$s was changed to something Kea does not accept, so it is not passed on. %3$s"),
	"unreadable": _("The file of %2$s on %1$s cannot be read, so it is not passed on. %3$s"),
	"include": _("The file of %2$s on %1$s includes other files. Those are not passed on, and neither is this one: put their content into the file itself."),
	"no-name": _("The file of %2$s on %1$s has high availability without the name of the server, so it is not passed on."),
	"two-addresses": _("The file of %2$s on %1$s listens on two addresses of the same network (%3$s). The other node cannot tell which of its own to use, so the file is not passed on."),
	"ha-removed": _("High availability was taken out of the file of %2$s on %1$s. That is not passed on, since both nodes would then serve on their own. Put it back there, or end the pair first.")
};

var JOINING = _("This node is joining the cluster and takes over the files of its partner first. It does nothing for the pair until that is done.");

/* The problems a user can have tried again once the reason is gone. */
var REFUSED = [ "invalid", "does-not-run", "no-contact", "not-installed", "not-written", "invalid-here" ];

/* Why the backend did not take a request, apart from the reasons above. */
var REQUESTS = {
	"no-pair": _("Kea on this node has no high availability with a partner."),
	"no-cluster": _("ha-cluster is not set up on this node, so nothing can be passed to the partner."),
	"joining": _("This node is joining the cluster and takes over the files of its partner first."),
	"newer": _("The shared configuration was written by a later version of luci-app-kea. Update this node first.")
};

/* Put values into a text: in order for "%s", by number for "%2$s". */
function fill(text, values) {
	var next = 0;

	return text.replace(/%(?:(\d)\$)?s/g, function(match, index) {
		return values[index ? index - 1 : next++];
	}).trim();
}

function nodeLabel(pair, name) {
	var node = (pair.nodes || []).filter(function(entry) {
		return entry.name === name;
	})[0];

	return (node && node.label) || name;
}

/* The other nodes, by their labels: "node2". */
function partners(pair) {
	return (pair.nodes || []).filter(function(node) {
		return !node.me;
	}).map(function(node) {
		return node.label || node.name;
	}).join(", ");
}

/* A read-only report deliberately omits diagnostic text. */
var SUMMARY = {
	"unapplied": _("%1$s has a saved change to another daemon. Applying %2$s would also apply that change."),
	"unapplied-invalid": _("%1$s has a file for another daemon that Kea does not accept. Applying %2$s would have Kea read that file as well."),
	"not-installed": _("%1$s lacks a package needed by %2$s."),
	"not-a-peer": _("%1$s cannot identify itself among the peers in the configuration of %2$s."),
	"unknown-name": _("This node does not know which server of the pair it is, so it neither takes nor passes on a change. One of its addresses has to be in the peer URL of this server under High availability, and the name of this server has to be its own."),
	"wrong-name": _("The configuration of %2$s on %1$s names the wrong server."),
	"other-mask": _("Check the network mask for %2$s on %1$s."),
	"no-address": _("%1$s has no matching local address for %2$s."),
	"two-addresses": _("%2$s on %1$s listens on two addresses in the same network.")
};

/* One line per node and reason; a reason several files share is told once. */
function problemLines(pair) {
	var groups = [];

	(pair.problems || []).forEach(function(problem) {
		var label = ITEM_LABELS[problem.item] || problem.item;
		var same = groups.filter(function(group) {
			return group.node === problem.node && group.code === problem.code && group.detail === problem.detail;
		})[0];

		if (same)
			same.items.push(label);
		else
			groups.push({ node: problem.node, code: problem.code, detail: problem.detail || "", items: [ label ] });
	});

	return groups.map(function(group) {
		var message = !group.detail && SUMMARY[group.code];

		return fill(message || PROBLEMS[group.code] || "%1$s, %2$s: " + group.code + " %3$s",
			[ nodeLabel(pair, group.node), group.items.join(", "), group.detail ]);
	});
}

/* What to tell when a request was not taken. */
function refusal(pair, reply) {
	if (REQUESTS[reply.code])
		return REQUESTS[reply.code];

	if (PROBLEMS[reply.code])
		return fill(PROBLEMS[reply.code],
			[ nodeLabel(pair, reply.node), ITEM_LABELS[reply.item] || reply.item, reply.detail || "" ]);

	return fill(_("The request was not taken: %s"), [ reply.error || _("no answer") ]);
}

function when(seconds) {
	return new Date(seconds * 1000).toLocaleString();
}

function replacedLines(pair) {
	return (pair.lost || []).map(function(entry) {
		var line = fill(entry.backup ?
			_("The change of %1$s made on %2$s (%3$s) was replaced by a later one made on %4$s: both were made while the nodes could not reach each other. The replaced file is the backup %5$s on %2$s, on the Configuration page.") :
			_("The change of %1$s made on %2$s (%3$s) was replaced by a later one made on %4$s: both were made while the nodes could not reach each other."),
			[ ITEM_LABELS[entry.item] || entry.item, nodeLabel(pair, entry.node), when(entry.time),
				nodeLabel(pair, entry.by), entry.backup ]);

		if (entry.services)
			line += " " + fill(_("Previous service settings on %1$s: %2$s."), [ nodeLabel(pair, entry.node),
				[ "dhcp6", "dhcp_ddns", "ctrl_agent" ].map(function(name) {
					return ITEM_LABELS[name] + " " + (entry.services[name] ? _("on") : _("off"));
				}).join(", ") ]);

		return line;
	});
}

/*
 * { kind, title, lines, replaced, canStart, canRetry, canStop }. The kind is
 *   none     this node is not one of a pair
 *   apart    the nodes keep separate configurations
 *   ok       they have the same one in force
 *   wait     a change is on its way
 *   bad      they differ
 */
function describe(pair) {
	var lines, latest, kind;

	if (!pair || !pair.pair)
		return { kind: "none", title: "", lines: [], replaced: [], canStart: false, canRetry: false, canStop: false };

	/* A file of a later version may say anything about that. */
	if (!pair.enabled && pair.file !== "newer")
		return {
			kind: "apart",
			title: _("The nodes of this pair keep separate configurations"),
			lines: pair.transport === "joining" ? [ JOINING ] : pair.transport === "no-cluster" ? [
				_("This server has a partner for high availability. The servers exchange their leases, but not their configuration: a change made here has to be made there as well. ha-cluster can keep the configuration the same: it has to pass files between the nodes for that (Config Sync), with at least one sync group switched on.")
			] : [
				fill(_("This server and %s stand in for each other, but only their leases are exchanged. A reservation or a pool changed on one node is missing on the other when that one takes over."), [ partners(pair) ]),
				_("Choose the node whose configuration is right and make it the one of both, on that node. From then on a change made on either node changes both.")
			],
			replaced: [],
			canStart: pair.transport === "ok" || pair.transport === "not-listed",
			canRetry: false,
			canStop: false
		};

	lines = problemLines(pair);
	kind = pair.level || "ok";

	if (pair.file === "newer") {
		lines = [ _("The shared configuration was written by a later version of luci-app-kea. This node leaves it alone until it is updated.") ];
		kind = "bad";
	}
	else if (pair.file === "damaged") {
		lines.unshift(_("The shared configuration in /etc/config/kea-pair is damaged. The service writes it anew; when this stays, see the system log."));
		kind = "bad";
	}

	if (pair.transport === "joining") {
		lines.unshift(JOINING);
		kind = kind === "ok" ? "wait" : kind;
	}
	else if (pair.transport === "no-cluster") {
		lines.unshift(_("ha-cluster does not pass files between the nodes at the moment: a change stays on its node. Start ha-cluster and check that it has a peer."));
		kind = "bad";
	}
	else if (pair.transport === "not-listed") {
		lines.unshift(_("ha-cluster on this node does not pass on the file of the pair. Add kea-pair to one of its sync groups, or switch the group on that has it."));
		kind = "bad";
	}

	if (!pair.service) {
		lines.unshift(_("The service kea-pair does not run on this node, so it neither takes nor passes on a change. Start it with /etc/init.d/kea-pair start."));
		kind = "bad";
	}

	if (kind === "ok") {
		Object.keys(pair.items || {}).forEach(function(name) {
			if (!latest || pair.items[name].time > latest.time)
				latest = pair.items[name];
		});

		lines = [ fill(_("A change made on this node or on %s changes both."), [ partners(pair) ]) ];

		if (latest)
			lines.push(fill(_("Last change: %1$s, made on %2$s."), [ when(latest.time), nodeLabel(pair, latest.author) ]));
	}

	return {
		kind: kind,
		title: {
			ok: _("The last reported configurations match"),
			wait: _("A change is on its way to both nodes"),
			bad: _("The pair is not identical")
		}[kind],
		lines: lines,
		replaced: replacedLines(pair),
		canStart: false,
		canRetry: (pair.problems || []).some(function(problem) {
			return REFUSED.indexOf(problem.code) >= 0;
		}),
		canStop: pair.file !== "newer"
	};
}

return baseclass.extend({
	describe: describe,
	refusal: refusal,
	partners: partners,
	/* For the test that every reason of the backend has words here. */
	reasons: Object.keys(PROBLEMS)
});
