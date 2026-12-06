#!/usr/bin/env python3
"""Works out how the XREAL Aura's raw sensor axes map onto the head frame.

The Aura streams its inertial data as 134-byte packets over TCP port 52998 on the glasses'
USB network link (169.254.x.1). Layout (little endian): u16 magic 0x3628, u64 timestamp (ns) at
offset 14, then six float32 at offset 34: gyro xyz (rad/s) and accel xyz (m/s^2).

Wear the glasses and follow the prompts. Prints a 3x3 signed matrix, head = M * raw.
Head frame: +X right, +Y up, +Z backward.
"""
import socket, struct, sys, time

PACKET = 134
HOSTS = ("169.254.2.1", "169.254.1.1")
PORT = 52998


def connect():
    for h in HOSTS:
        s = socket.socket()
        s.settimeout(2)
        try:
            s.connect((h, PORT))
            s.settimeout(0.5)
            return s, h
        except OSError:
            s.close()
    sys.exit("Could not reach the glasses on port 52998. Are they plugged in (USB only is enough)?")


def samples(sock, seconds):
    buf = b""
    end = time.time() + seconds
    out = []
    while time.time() < end:
        try:
            d = sock.recv(65536)
        except socket.timeout:
            continue
        if not d:
            break
        buf += d
        while len(buf) >= PACKET:
            p, buf = buf[:PACKET], buf[PACKET:]
            if struct.unpack_from("<H", p, 0)[0] != 0x3628:
                buf = b""   # lost sync; drop and resync on the next read
                break
            ts = struct.unpack_from("<Q", p, 14)[0]
            v = struct.unpack_from("<6f", p, 34)
            out.append((ts, v[:3], v[3:]))
    return out


def countdown(msg, n=3):
    print(msg)
    for i in range(n, 0, -1):
        print(f"  {i}...", flush=True)
        time.sleep(1)
    print("  go", flush=True)


def norm(v):
    m = sum(x * x for x in v) ** 0.5
    return tuple(x / m for x in v)


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def snap(v):
    """Nearest signed unit axis."""
    i = max(range(3), key=lambda k: abs(v[k]))
    return tuple((1 if v[i] > 0 else -1) if k == i else 0 for k in range(3))


def integrate(s):
    tot = [0.0, 0.0, 0.0]
    for (t0, g0, _), (t1, _, _) in zip(s, s[1:]):
        dt = (t1 - t0) / 1e9
        if 0 < dt < 0.1:
            for k in range(3):
                tot[k] += g0[k] * dt
    return tot


sock, host = connect()
print("connected to", host)
sock.settimeout(0.5)

countdown("1/3  Sit level, look straight ahead and hold STILL for 3 s.")
still = samples(sock, 3)
acc = [sum(a[k] for _, _, a in still) / len(still) for k in range(3)]
up = norm(acc)
print("   up (raw) =", tuple(round(x, 3) for x in up), f"|a|={sum(x*x for x in acc)**.5:.2f} m/s^2")

countdown("2/3  Turn your head LEFT about 90 degrees, hold, then come back to centre (about 5 s).")
turn = samples(sock, 5)
yaw = integrate(turn)

countdown("3/3  Nod DOWN about 45 degrees, hold, then back up (about 5 s).")
nod = samples(sock, 5)
pitch = integrate(nod)

# Left turn is rotation about +up; the integral of the peak is lost once you return, so use the
# mean gyro over the samples with the largest rate on the up axis instead.
def peak_dir(s):
    big = sorted(s, key=lambda x: -sum(c * c for c in x[1]))[: max(10, len(s) // 20)]
    return [sum(x[1][k] for x in big) / len(big) for k in range(3)]

yaw_dir, pitch_dir = peak_dir(turn), peak_dir(nod)
print("   left-turn peak gyro (raw, rad/s):", tuple(round(x, 2) for x in yaw_dir))
print("   nod peak gyro (raw, rad/s):", tuple(round(x, 2) for x in pitch_dir))

# The first big excursion of the left turn is a left turn: rotation about +up.
first = [x for x in turn if sum(c * c for c in x[1]) > 0.25][:50]
yaw_first = [sum(x[1][k] for x in first) / max(len(first), 1) for k in range(3)]
up_axis = snap(up)
left_sign = 1 if sum(yaw_first[k] * up_axis[k] for k in range(3)) > 0 else -1
# first excursion of the nod is looking down: rotation about -right = +left
first_n = [x for x in nod if sum(c * c for c in x[1]) > 0.1][:50]
nod_first = [sum(x[1][k] for x in first_n) / max(len(first_n), 1) for k in range(3)]
left_axis = snap(nod_first)
right_axis = tuple(-c for c in left_axis)

# Rows of M are the head axes expressed in raw sensor axes.
x_head = right_axis
y_head = up_axis
z_head = cross(x_head, y_head)
print()
print("up axis in raw sensor axes:   ", y_head)
print("right axis in raw sensor axes:", x_head)
print("back axis in raw sensor axes: ", z_head)
print("left turn gave", "positive" if left_sign > 0 else "NEGATIVE", "rotation about up",
      "(expected positive; if negative the gyro sign is flipped)")
print()
print("head = (%s, %s, %s)" % tuple(
    " + ".join(f"{int(c):+d}*raw[{k}]" for k, c in enumerate(row) if c) for row in (x_head, y_head, z_head)))
print("Send this output back.")
