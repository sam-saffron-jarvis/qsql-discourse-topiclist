#!/usr/bin/env python3
"""Loopback PostgreSQL relay, with an independent delay for each TCP chunk."""
from collections import deque
from pathlib import Path
from select import select
from socket import AF_INET, IPPROTO_TCP, SOCK_STREAM, TCP_NODELAY, SOL_SOCKET, SO_REUSEADDR, create_connection, socket
from threading import Thread
from time import monotonic
import sys


def relay(client, target, delay):
    try:
        with client, create_connection(("127.0.0.1", target), timeout=3) as server:
            peers = {client: server, server: client}
            outgoing = {client: deque(), server: deque()}
            for connection in peers:
                connection.settimeout(3)
                connection.setsockopt(IPPROTO_TCP, TCP_NODELAY, 1)
            while True:
                deadlines = [queue[0][0] for queue in outgoing.values() if queue]
                timeout = max(0, min(deadlines) - monotonic()) if deadlines else None
                readable, _, _ = select(peers, [], [], timeout)
                for source in readable:
                    data = source.recv(65536)
                    if not data:
                        return
                    outgoing[peers[source]].append((monotonic() + delay, data))
                now = monotonic()
                for dest, queue in outgoing.items():
                    while queue and queue[0][0] <= now:
                        _, data = queue.popleft()
                        dest.sendall(data)
    except (ConnectionError, TimeoutError):
        pass  # The other end closed or stalled; disconnect both ends.


def main(target, delay, ready):
    with socket(AF_INET, SOCK_STREAM) as listener:
        listener.setsockopt(SOL_SOCKET, SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        # Shell waits for the atomic ready file before connecting.
        tmp = Path(str(ready) + ".tmp")
        tmp.write_text(str(listener.getsockname()[1]) + "\n")
        tmp.replace(ready)
        while True:
            client, _ = listener.accept()
            Thread(target=relay, args=(client, target, delay), daemon=True).start()


if __name__ == "__main__":
    main(int(sys.argv[1]), float(sys.argv[2]) / 2000, Path(sys.argv[3]))
