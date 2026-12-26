"""Answers on every TCP and UDP port the outgoing filter test probes."""
import socket
import threading


def tcp(port):
    s = socket.create_server(("0.0.0.0", port))
    while True:
        conn, _ = s.accept()
        conn.close()


def udp(address, port):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind((address, port))
    while True:
        data, peer = s.recvfrom(64)
        s.sendto(data, peer)


for p in (22, 53, 80, 443):
    threading.Thread(target=tcp, args=(p,)).start()
for a, p in (("100.100.100.100", 53), ("100.64.77.10", 123)):
    threading.Thread(target=udp, args=(a, p)).start()
