# ruff: noqa: F821 - the names come from the NixOS test driver and incus-scenario.py
# After the scenario, with `userns` (incus-nspawn.nix): Incus is on the delegated dataset, the
# container's root cannot leave its user namespace or its dataset, and what a boot leaves
# behind is swept.
DATASET = "tank/scratch/rakazo"


def attempt(cmd):
    """As the container's root; (exit status, output)."""
    return host.execute(inside(cmd) + " 2>&1", timeout=120)


def refused(cmd, why=None):
    code, out = attempt(cmd)
    note(f"{cmd}  ->  {code} {out.strip()[-200:]}")
    assert code != 0, (cmd, out)
    if why:
        assert why in out.lower(), (cmd, out)


def host_state():
    return host.succeed(
        "zfs get -H -o name,property,value quota,zoned,readonly,mountpoint tank tank/other tank/replica tank/scratch "
        + DATASET
        + " && zfs list -H -o name -t snapshot -r tank/other tank/replica && cat /srv/other/file"
        " /proc/sys/kernel/core_pattern /proc/sys/kernel/modprobe && zpool get -H -o value comment,health tank"
        " && findmnt -n -o OPTIONS /nix/store"
    )


with subtest("root in the container is nobody on the host"):
    pid = host.succeed("machinectl show rakazo -p Leader --value").strip()
    assert host.succeed(f"stat -c %u /proc/{pid}").strip() == "1073741824"
    capabilities = int(sh("grep CapBnd /proc/1/status").split()[1], 16)
    assert not capabilities & (1 << 39), "CAP_BPF is not needed"
    # its files are its own ids on the host's disk, as without a user namespace
    root = "/var/lib/nixos-containers/rakazo"
    assert host.succeed(f"stat -c %u {root}/etc {root}/root").split() == ["0", "0"]

with subtest("Incus is on the delegated dataset, a computer is a clone with a limit"):
    rpc("computer/boot", {"botId": bot_id})
    [third] = instances()
    rows = sh(f"zfs list -H -p -r -o name,origin,quota,refquota {DATASET}")
    note(rows)
    assert sh(f"zfs get -H -o value quota {DATASET}").strip() == "8G"
    [computer] = [r.split("\t") for r in rows.splitlines() if "/pool/containers/" in r]
    assert "/pool/images/" in computer[1], computer
    assert str(1 << 30) in computer[2:], computer
    assert sh("findmnt -n -o SOURCE /var/lib/incus").strip() == f"{DATASET}/state"
    full = bot_sh(
        third["name"],
        owner,
        "head -c 1500000000 /dev/urandom > /tmp/big; stat -c %s /tmp/big; rm /tmp/big",
    )
    note(full)
    assert "quota" in full["output"].lower(), full
    limits = sh(f"incus config show --project {PROJECT} {third['name']} --expanded")
    assert "limits.memory" in limits, limits

before = host_state()

with subtest("other datasets are out of reach"):
    listed = sh("zfs list -H -o name -t all").split()
    assert not [n for n in listed if n.startswith(("tank/other", "tank/replica"))], (
        listed
    )
    for cmd in [
        "zfs destroy -r tank/other",
        "zfs snapshot tank/other@mine",
        "set -o pipefail; zfs send tank/other@s | cat > /dev/null",
        "zfs clone tank/other@s tank/scratch/rakazo/stolen",
        "zfs rollback tank/other@s",
        "zfs set mountpoint=/x tank/other",
        "zfs create tank/mine",
        "zfs create tank/scratch/mine",
        "zfs rename tank/scratch/rakazo/pool tank/mine",
        "zfs allow -e destroy tank",
        "mkdir -p /run/x && mount -i -t zfs tank/other /run/x",
        "mkdir -p /run/x && mount -i -t zfs tank/replica /run/x",
        "mkdir -p /run/x && mount -i -t zfs -o ro tank/replica /run/x",
        "mkdir -p /run/x && mount -i -t zfs tank/replica@s /run/x",
        "zfs mount tank/replica",
        "echo 'return zfs.sync.destroy(\"tank/replica@s\")' > /tmp/l && zfs program tank /tmp/l",
        "zfs hold mine tank/replica@s",
        "zfs send tank/scratch/rakazo/nothing@x | zfs receive tank/replica/in",
        "mkdir -p /run/x && mount -i -t zfs tank/other@s /run/x",
    ]:
        refused(cmd)

with subtest("its own limits are the host's to set"):
    for cmd in [
        f"zfs set quota=none {DATASET}",
        f"zfs set quota=100G {DATASET}",
        f"zfs set zoned=off {DATASET}",
        f"zfs create {DATASET}/x && zfs set zoned=off {DATASET}/x",
        f"zfs create -o zoned=off {DATASET}/y",
        "zfs set quota=100G tank/scratch",
        "zfs unzone /proc/self/ns/user " + DATASET,
        "zfs zone /proc/self/ns/user tank/other",
        "unshare -U zfs zone /proc/self/ns/user " + DATASET,
    ]:
        refused(cmd)
    # and nothing it sets below is acted on by the host
    sh(f"zfs set mountpoint=/etc/evil canmount=on {DATASET}/x")
    host.succeed("zfs mount -a", "! test -e /etc/evil")
    sh(f"zfs destroy {DATASET}/x")

with subtest("the pool is out of reach"):
    for cmd in [
        "zpool export -f tank",
        "zpool destroy -f tank",
        "zpool scrub tank",
        "zpool set comment=mine tank",
        "zpool offline tank /dev/vdc",
        "zpool checkpoint tank",
        "zpool events -c",
        "zpool create mine /dev/vda",
        "truncate -s 100M /tmp/f && zpool create mine /tmp/f",
    ]:
        refused(cmd)

with subtest("the kernel, the host's processes and its Nix daemon are out of reach"):
    for cmd in [
        "echo '|/x' > /proc/sys/kernel/core_pattern",
        "mkdir -p /run/p && mount -t proc proc /run/p && echo '|/x' > /run/p/sys/kernel/core_pattern",
        "mountpoint -q /run/p || mount -t proc proc /run/p; echo /x > /run/p/sys/kernel/modprobe",
        "mountpoint -q /run/p || mount -t proc proc /run/p; echo b > /run/p/sysrq-trigger",
        "mountpoint -q /run/p || mount -t proc proc /run/p; head -c 1 /run/p/kcore",
        "mkdir -p /run/s && mount -t sysfs sysfs /run/s && echo mem > /run/s/power/state",
        "mountpoint -q /run/s || mount -t sysfs sysfs /run/s; echo 1 > /run/s/module/zfs/parameters/zfs_flags",
        "mountpoint -q /run/s || mount -t sysfs sysfs /run/s; f=$(ls -d /run/s/block/vd*/ | head -1); echo 1 > $f/queue/read_ahead_kb",
        "mkdir -p /run/d && mount -t debugfs debugfs /run/d",
        "mkdir -p /run/d && mount -t bpf bpf /run/d && ls /run/d/progs.debug && false",
        "mknod /tmp/vda b 254 0",
        "head -c 1 /dev/vda",
        "head -c 1 /dev/mem",
        "head -c 1 /dev/kmsg",
        "dmesg",
        "mount -o remount,rw,bind /nix/store",
        "touch /nix/store/mine",
        "unshare -m sh -c 'mount --bind /nix/store /run/x && mount -o remount,rw,bind /run/x && touch /run/x/mine'",
        "NIX_REMOTE=daemon nix-store --add /etc/hostname",
        "ls /proc/1/root/srv/other",
        "ls /run/nesting",
        "chroot /proc/1/root ls /srv/other",
    ]:
        refused(cmd)
    # no process of the host's is even visible
    assert "container-delegate" not in sh("ps -eo args")

with subtest("a computer's root is further in still"):
    for script in [
        "echo x > /proc/sys/kernel/core_pattern",
        "echo b > /proc/sysrq-trigger",
        "ls /run/nesting /srv/other",
    ]:
        code, out = attempt(
            f"incus exec --project {PROJECT} {third['name']} --user 0 -- /bin/bash -c {shlex.quote(script)}"
        )
        note(f"computer root: {script} -> {code} {out.strip()[-200:]}")
        assert code != 0, (script, out)

with subtest("a computer has no part in the delegation"):
    # Incus binds /dev/zfs into computers. A computer is a user namespace nested in this one,
    # as these are, and ZFS knows only the one the dataset was delegated to.
    for cmd in [
        f"unshare --user --map-root-user zfs list {DATASET}",
        f"unshare --user --map-root-user zfs create {DATASET}/z",
        f"unshare --user --map-root-user zfs destroy -r {DATASET}/state",
        "unshare --user --map-root-user zfs list tank",
        "unshare --user --map-root-user zpool export tank",
    ]:
        refused(cmd)

with subtest("nothing of the host's has changed"):
    assert host_state() == before, (before, host_state())
    host.succeed("! ls /nix/store/mine")

with subtest("the dataset's quota is a wall, and the container lives through it"):
    # Brought close first: filling all 8G takes a slow disk longer than `attempt` waits.
    host.succeed("zpool sync tank")
    used = int(host.succeed(f"zfs get -Hp -o value used {DATASET}"))
    quota = used + (1 << 29)
    host.succeed(f"zfs set quota={quota} {DATASET}")
    code, out = attempt(
        f"zfs create -o mountpoint=legacy {DATASET}/fill && mkdir -p /run/fill"
        f" && mount -i -t zfs {DATASET}/fill /run/fill && head -c 2G /dev/urandom > /run/fill/f"
    )
    note(f"{code} {out[-300:]}")
    assert code != 0 and "quota" in out.lower(), (code, out)
    host.succeed("zpool sync tank")
    assert int(host.succeed(f"zfs get -Hp -o value used {DATASET}")) <= quota + (
        1 << 29
    )
    sh(f"umount /run/fill; zfs destroy {DATASET}/fill")
    host.succeed(f"zfs set quota=8G {DATASET}")
    # An Incus that had something to write meanwhile tries again about now, and can crash at it
    # (UvWriterSubmit, in libraft). systemd starts it again, and the computers run on.
    host.succeed("sleep 5")
    host.wait_until_succeeds(
        inside(f"incus list --project {PROJECT} --format json"), timeout=120
    )


# The session, where a restart of the container does not take it.
sh(f"cp {JAR} /var/lib/session.jar")
JAR = "/var/lib/session.jar"


def restarted():
    try:
        for unit in ["rakazo-incus-setup", "rakazo-api", "rakazo-worker", "rakazo-web"]:
            stack.wait_for_unit(f"{unit}.service", timeout=300)
    except Exception:
        note(
            sh(
                "systemctl --failed --no-pager; journalctl -b --no-pager -o cat -n 80"
                " -u rakazo-incus-setup -u rakazo-incus-storage -u incus-preseed -u incus-nesting-mounts"
            )
        )
        raise
    for _ in IMAGES:
        stack.wait_for_unit("docker-registry.service", timeout=300)


def works_again(why):
    assert instances() == [], (why, instances())
    status = rpc("computer/boot", {"botId": bot_id})
    assert status["state"] == "running", (why, status)
    [again] = instances()
    got = bot_sh(again["name"], owner, "cat /home/rakazo/proj/a.txt")
    assert got["output"].strip() == "data", (why, got)


with subtest("a restart sweeps the computer that was running, and keeps the image"):
    [running] = instances()
    # In the middle of a DNS query over TCP: dnsmasq has a process for it, which SIGTERM does
    # not end. Left to itself it holds up the stop until systemd kills the container.
    lookup = (
        "exec 3<>/dev/tcp/$(ip -4 route show default | cut -d' ' -f3)/53; sleep 900"
    )
    sh(
        f"incus exec {running['name']} --project {PROJECT} --"
        f" systemd-run --unit=lookup /run/current-system/sw/bin/bash -lc {shlex.quote(lookup)}"
    )
    host.wait_until_succeeds(inside("test $(pgrep -cx dnsmasq) -ge 2"), timeout=60)
    images = sh(f"zfs list -H -o name -r {DATASET}/pool/images")
    host.succeed("systemctl stop container@rakazo", timeout=900)
    # stopped, it has left nothing mounted or delegated
    host.succeed("! systemctl is-active container-delegate@rakazo")
    assert DATASET not in host.succeed("cat /proc/mounts")
    host.succeed("systemctl start container@rakazo", timeout=900)
    restarted()
    assert sh(f"zfs list -H -o name -r {DATASET}/pool/images") == images
    works_again("restart")

with subtest("a guest's reboot is delegated to anew"):
    host.execute(inside("systemctl reboot"))
    host.wait_until_succeeds(
        "journalctl -u container-delegate@rakazo | grep -c 'set up for' | grep -qx 3",
        timeout=600,
    )
    restarted()
    works_again("reboot")

with subtest("killed with a computer running, the next start sweeps it"):
    host.execute("systemctl kill -s KILL container@rakazo")
    host.wait_until_fails("systemctl is-active container@rakazo", timeout=120)
    # Killed, nspawn leaves a mount that it refuses the first start after for, and takes
    # away as it does. Whatever starts the container tries again.
    host.wait_until_succeeds(
        "systemctl reset-failed container@rakazo; systemctl start container@rakazo",
        timeout=900,
    )
    restarted()
    works_again("killed")

with subtest("on a node that never ran it, an empty dataset is filled again"):
    host.succeed("systemctl stop container@rakazo", timeout=900)
    host.succeed(
        f"zfs destroy -r {DATASET} && zfs create -o zoned=on -o quota=8G {DATASET}",
        "systemctl start container@rakazo",
        timeout=900,
    )
    restarted()
    works_again("another node")
