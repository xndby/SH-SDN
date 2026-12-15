#!/bin/sh
# 在 PT1500-H10 (ImmortalWrt) 上一键部署「日常纯桥接 <-> 应急主路由」双模式切换模块与 LuCI 页面
# 用法：将 dual-mode/ 目录 scp 到光猫 /tmp/dual-mode 后执行：sh /tmp/dual-mode/install.sh
set -e

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"

mkdir -p /etc/h10-modes/orig /etc/h10-modes/bridge /etc/h10-modes/router \
         /etc/nftables.d /www/luci-static/resources/view/h10

# 1. 首次安装前保留原始配置
if [ ! -f /etc/h10-modes/orig/network ]; then
	cp /etc/config/network /etc/config/dhcp /etc/config/firewall /etc/h10-modes/orig/
fi

# 2. 部署两套模式模板、nftables 防火墙与切换脚本
cp -f "$SRC_DIR/modes/bridge/"* /etc/h10-modes/bridge/
cp -f "$SRC_DIR/modes/router/"* /etc/h10-modes/router/
cp -f "$SRC_DIR/nftables/90-ros-firewall.nft" /etc/nftables.d/90-ros-firewall.nft
cp -f "$SRC_DIR/switch-mode.sh" /root/switch-mode.sh
chmod +x /root/switch-mode.sh

# 3. 部署独立 LuCI 页面（admin/onu/mode，零侵入官方插件）
cp -f "$SRC_DIR/luci/usr/share/rpcd/ucode/luci.h10-mode" /usr/share/rpcd/ucode/luci.h10-mode
chmod +x /usr/share/rpcd/ucode/luci.h10-mode
cp -f "$SRC_DIR/luci/usr/share/luci/menu.d/luci-app-h10-mode.json" /usr/share/luci/menu.d/luci-app-h10-mode.json
cp -f "$SRC_DIR/luci/usr/share/rpcd/acl.d/luci-app-h10-mode.json" /usr/share/rpcd/acl.d/luci-app-h10-mode.json
cp -f "$SRC_DIR/luci/www/luci-static/resources/view/h10/mode.js" /www/luci-static/resources/view/h10/mode.js

# 4. 写入 /etc/sysupgrade.conf，确保日后升级固件不丢失
for p in \
	/etc/h10-modes/ \
	/root/switch-mode.sh \
	/etc/nftables.d/90-ros-firewall.nft \
	/usr/share/rpcd/ucode/luci.h10-mode \
	/usr/share/luci/menu.d/luci-app-h10-mode.json \
	/usr/share/rpcd/acl.d/luci-app-h10-mode.json \
	/www/luci-static/resources/view/h10/mode.js
do
	grep -qxF "$p" /etc/sysupgrade.conf 2>/dev/null || echo "$p" >> /etc/sysupgrade.conf
done

# 5. 刷新 LuCI 缓存并校验防火墙规则
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
/etc/init.d/rpcd restart
/etc/init.d/uhttpd restart
fw4 check && fw4 reload

echo "部署完成！请打开 LuCI -> ONU -> 模式切换 (admin/onu/mode) 填写 PPPoE 凭据并按需切换模式。"
