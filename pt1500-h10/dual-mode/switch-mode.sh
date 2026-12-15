#!/bin/sh
# PT1500-H10 双模式一键切换脚本（日常纯桥接 <-> 应急主路由）
set -e

MODE_DIR="/etc/h10-modes"
STATE_FILE="/etc/h10-modes/current_mode"

detect_mode() {
	if [ -f "$STATE_FILE" ]; then
		cat "$STATE_FILE"
	elif uci -q get network.wan.proto | grep -qx 'pppoe'; then
		echo "router"
	elif uci -q get network.wan_mgmt.device | grep -qx 'br-wan'; then
		echo "bridge"
	else
		echo "default"
	fi
}

# 切离 router 模式前，自动保存已填写的 PPPoE 凭据到模板，避免下次切换丢失
preserve_pppoe_creds() {
	CUR_PROTO="$(uci -q get network.wan.proto 2>/dev/null || true)"
	if [ "$CUR_PROTO" = "pppoe" ]; then
		PPPOE_USER="$(uci -q get network.wan.username 2>/dev/null || true)"
		PPPOE_PASS="$(uci -q get network.wan.password 2>/dev/null || true)"
		if [ -n "$PPPOE_USER" ]; then
			uci -c "$MODE_DIR/router" set network.wan.username="$PPPOE_USER"
			uci -c "$MODE_DIR/router" set network.wan.password="$PPPOE_PASS"
			uci -c "$MODE_DIR/router" commit network
		fi
	fi
}

apply_mode() {
	TARGET="$1"
	[ "$TARGET" = "bridge" ] || [ "$TARGET" = "router" ] || {
		echo "Usage: $0 {bridge|router|status|save-pppoe <user> <pass>}" >&2
		exit 1
	}

	preserve_pppoe_creds

	ORIG_DUID="$(uci -q get network.globals.dhcp_default_duid 2>/dev/null || true)"

	cp -f "$MODE_DIR/$TARGET/network"  /etc/config/network
	cp -f "$MODE_DIR/$TARGET/dhcp"     /etc/config/dhcp
	cp -f "$MODE_DIR/$TARGET/firewall" /etc/config/firewall

	if [ -n "$ORIG_DUID" ]; then
		uci set network.globals.dhcp_default_duid="$ORIG_DUID"
		uci commit network
	fi

	echo "$TARGET" > "$STATE_FILE"

	/etc/init.d/network restart
	/etc/init.d/dnsmasq restart
	/etc/init.d/odhcpd restart 2>/dev/null || true
	/etc/init.d/firewall restart
	logger -t h10-mode "Switched H10 mode to: $TARGET"
}

case "${1:-status}" in
	status)
		detect_mode
		;;
	bridge|router)
		apply_mode "$1"
		;;
	save-pppoe)
		[ -n "${2:-}" ] || { echo "Missing PPPoE username" >&2; exit 1; }
		uci -c "$MODE_DIR/router" set network.wan.username="$2"
		uci -c "$MODE_DIR/router" set network.wan.password="${3:-}"
		uci -c "$MODE_DIR/router" commit network
		if [ "$(detect_mode)" = "router" ]; then
			uci set network.wan.username="$2"
			uci set network.wan.password="${3:-}"
			uci commit network
			ifup wan 2>/dev/null || true
		fi
		echo "PPPoE credentials saved."
		;;
	*)
		echo "Usage: $0 {bridge|router|status|save-pppoe <user> <pass>}" >&2
		exit 1
		;;
esac
