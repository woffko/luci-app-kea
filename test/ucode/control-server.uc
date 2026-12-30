// A stand-in for the control socket of a Kea daemon, for test/ucode/runtime.uc.
//
//   ucode control-server.uc PATH reply    answer one command like Kea does
//   ucode control-server.uc PATH large    the same with more than a megabyte
//   ucode control-server.uc PATH silent   take one command and say nothing
//
// It serves one connection and removes its socket.

'use strict';

import * as socket from 'socket';
import * as fs from 'fs';

const path = ARGV[0];
const server = socket.create(socket.AF_UNIX, socket.SOCK_STREAM);

// It gets its name when it can be connected to.
if (!server || !server.bind({ path: path + '.new' }) || !server.listen() || !fs.rename(path + '.new', path))
	exit(1);

socket.poll(5000, server);

const conn = server.accept();

if (conn) {
	socket.poll(2000, conn);

	const request = json(conn.recv(4096));

	if (ARGV[1] == 'silent')
		socket.poll(4000, [ conn, socket.POLLHUP ]);
	else {
		const reply = { result: 0, arguments: { command: request.command, sockets: { status: 'ready' } } };

		if (ARGV[1] == 'large') {
			reply.arguments.reservations = [];

			for (let i = 0; i < 5000; i++)
				push(reply.arguments.reservations, { hostname: sprintf('host-%0250d', i) });
		}

		let text = sprintf('%J', reply);

		// One call may take only a part of it.
		while (length(text)) {
			const sent = conn.send(text);

			if (!sent)
				break;

			text = substr(text, sent);
		}
	}

	conn.close();
}

server.close();
fs.unlink(path);
