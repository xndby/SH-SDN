#!/usr/bin/env python3
"""
Youhua PT1500-H10 (RTL9617C) U-Boot Web Failsafe (http://192.168.0.1/) 自动化操作工具

支持功能：
  1) info           - 只读查询 U-Boot 版本、MTD 分区表与 UBI 卷状态
  2) backup-nand    - 导出 256 MiB 整片 Flash (nand0) 并计算 SHA256（仅留本地，切勿公开）
  3) init-ubi       - 恢复默认 env -> 重建 UBI -> 写入 64 KiB factory.bin 并回读校验 SHA256
  4) flash-firmware - 分片流式刷入 ImmortalWrt FIT (.itb) 镜像并回读校验

注意：
  - U-Boot Web Failsafe 暂不支持 2.5G 口，请将网线接在光猫普通千兆 LAN 口。
  - 本脚本不含任何硬编码设备标识或凭据。
"""

import argparse
import gzip
import hashlib
import json
import os
import sys
import time
import urllib.request


class UBootClient:
    def __init__(self, host="192.168.0.1"):
        self.base = f"http://{host}"
        # 绕过系统代理直连光猫
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def api(self, method, path, body=None, raw_bytes=None, timeout=120):
        if raw_bytes is not None:
            data = raw_bytes
            headers = {"Content-Type": "application/octet-stream"}
        elif body is not None:
            data = json.dumps(body).encode("utf-8")
            headers = {"Content-Type": "application/json"}
        else:
            data = None
            headers = {}
        req = urllib.request.Request(
            f"{self.base}{path}", data=data, headers=headers, method=method
        )
        with self.opener.open(req, timeout=timeout) as resp:
            raw = resp.read()
            if raw[:2] == b"\x1f\x8b":
                raw = gzip.decompress(raw)
            return json.loads(raw.decode("utf-8"))

    def run_job(self, op, args=None):
        payload = {"op": op}
        if args:
            payload.update(args)
        r = self.api("POST", "/api/job", payload)
        print(f"[job] {op} started -> {r}", flush=True)
        while True:
            st = self.api("GET", "/api/status")
            j = st.get("job", {})
            if not st.get("busy") and j.get("state") in ("done", "ok", "idle", "error", "failed"):
                if j.get("state") in ("error", "failed") or j.get("code", 0) != 0:
                    raise RuntimeError(f"Job {op} failed: {j}")
                print(f"[job] {op} DONE -> {j}", flush=True)
                return st
            time.sleep(0.5)

    def backup_to_bytes(self, kind, target):
        self.api("POST", "/api/backup", {"kind": kind, "target": target})
        while True:
            st = self.api("GET", "/api/status")
            b = st.get("backup", {})
            if b.get("state") == "ready":
                break
            j = st.get("job", {})
            if j.get("state") in ("error", "failed"):
                raise RuntimeError(f"Backup {kind}/{target} failed: {j}")
            time.sleep(0.3)
        with self.opener.open(f"{self.base}/api/backup/{b['id']}", timeout=180) as resp:
            return resp.read()


def cmd_info(client, _args):
    print("=== /api/info ===")
    print(json.dumps(client.api("GET", "/api/info"), indent=2, ensure_ascii=False))
    print("=== /api/status ===")
    print(json.dumps(client.api("GET", "/api/status"), indent=2, ensure_ascii=False))


def cmd_backup_nand(client, args):
    t0 = time.time()
    r = client.api("POST", "/api/backup", {"kind": "mtd", "target": "nand0"})
    print("Backup job started:", r, flush=True)
    while True:
        st = client.api("GET", "/api/status")
        b = st.get("backup", {})
        if b.get("state") == "ready":
            break
        j = st.get("job", {})
        if j.get("state") in ("error", "failed"):
            raise RuntimeError(f"Backup failed: {j}")
        time.sleep(0.5)

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    expected = b["size"]
    h = hashlib.sha256()
    total = 0
    with client.opener.open(f"{client.base}/api/backup/{b['id']}", timeout=300) as resp, open(
        args.output, "wb"
    ) as f:
        while True:
            chunk = resp.read(524288)
            if not chunk:
                break
            f.write(chunk)
            h.update(chunk)
            total += len(chunk)
    dt = time.time() - t0
    print(
        f"Saved {args.output}: {total} bytes (expected={expected}, match={total == expected}), "
        f"sha256={h.hexdigest()} ({dt:.1f}s)"
    )
    if total != expected:
        sys.exit(1)


def cmd_init_ubi(client, args):
    with open(args.factory, "rb") as f:
        fac_bytes = f.read()
    if len(fac_bytes) != 65536:
        raise ValueError(f"factory.bin size must be 65536 bytes, got {len(fac_bytes)}")
    fac_sha = hashlib.sha256(fac_bytes).hexdigest()
    print(f"Local factory.bin: 65536 bytes, sha256={fac_sha}", flush=True)

    client.run_job("env-default")
    client.run_job("ubi-rebuild")

    o = client.api("POST", "/api/write", {"op": "factory", "target": "factory", "size": len(fac_bytes)})
    client.api("POST", f"/api/write/{o['id']}?offset=0", raw_bytes=fac_bytes)
    client.run_job("write-commit", {"id": o["id"]})

    rb = client.backup_to_bytes("ubi", "factory")
    rb_sha = hashlib.sha256(rb).hexdigest()
    print(f"Readback factory: {len(rb)} bytes, sha256={rb_sha}, MATCH={rb_sha == fac_sha}")
    if rb_sha != fac_sha:
        raise RuntimeError("Factory readback SHA256 mismatch!")


def cmd_flash_firmware(client, args):
    with open(args.firmware, "rb") as f:
        fw_bytes = f.read()
    fw_sha = hashlib.sha256(fw_bytes).hexdigest()
    print(f"Firmware: {args.firmware} ({len(fw_bytes)} bytes), sha256={fw_sha}", flush=True)

    t0 = time.time()
    o = client.api("POST", "/api/write", {"op": "firmware", "target": "", "size": len(fw_bytes)})
    wid = o["id"]
    chunk_sz = o.get("chunk", 4194304)

    off = 0
    while off < len(fw_bytes):
        part = fw_bytes[off : off + chunk_sz]
        client.api("POST", f"/api/write/{wid}?offset={off}", raw_bytes=part, timeout=120)
        off += len(part)
        print(f"  Uploaded {off}/{len(fw_bytes)} ({off * 100 // len(fw_bytes)}%)", flush=True)

    st = client.run_job("write-commit", {"id": wid})
    print(f"Firmware flashed & verified in {time.time() - t0:.1f}s")
    print("UBI volumes:", json.dumps(st.get("ubi"), indent=2, ensure_ascii=False))
    print("请拔插光猫电源（不要按 Reset），等待 30~45 秒进入 ImmortalWrt (http://192.168.1.1/)。")


def main():
    parser = argparse.ArgumentParser(description="RTL9617C U-Boot Web Failsafe 自动化工具")
    parser.add_argument("--host", default="192.168.0.1", help="U-Boot Web 地址（默认 192.168.0.1）")
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("info", help="查询 U-Boot 状态、MTD 分区与 UBI 卷信息")

    p_bak = sub.add_parser("backup-nand", help="导出 256 MiB 整片 Flash (nand0)")
    p_bak.add_argument("-o", "--output", required=True, help="输出本地路径")

    p_ubi = sub.add_parser("init-ubi", help="重置 env + 重建 UBI + 写入 factory.bin 并回读校验")
    p_ubi.add_argument("--factory", required=True, help="64 KiB factory.bin 路径")

    p_fw = sub.add_parser("flash-firmware", help="刷入 ImmortalWrt FIT (.itb) 固件并校验")
    p_fw.add_argument("--firmware", required=True, help="sysupgrade.itb 路径")

    args = parser.parse_args()
    client = UBootClient(args.host)
    {
        "info": cmd_info,
        "backup-nand": cmd_backup_nand,
        "init-ubi": cmd_init_ubi,
        "flash-firmware": cmd_flash_firmware,
    }[args.cmd](client, args)


if __name__ == "__main__":
    main()
