# WARP-Healer — OpenWrt packages: the daemon, the LuCI app and the ru translation.
# Everything is plain shell/JS, so all three packages are architecture independent
# (PKGARCH:=all) and install on any target.
#
# Built with OpenWrt 25.12 SDK (.apk) and OpenWrt 21.02 SDK (.ipk) in CI;
# a buildroot feed works identically.
include $(TOPDIR)/rules.mk

PKG_NAME:=warp-healer
PKG_VERSION:=1.1.18
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_MAINTAINER:=WARP-Healer contributors

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)

include $(INCLUDE_DIR)/package.mk

define Package/warp-healer
  SECTION:=net
  CATEGORY:=Network
  TITLE:=WARP tunnel healer for AmneziaWG/WireGuard
  URL:=https://github.com/WIN4ig/WARP-Healer
  # awg/wg tools themselves come from the AmneziaWG / WireGuard feeds;
  # ip (ip-tiny or ip-full) is required because the probe interface needs `ip rule ... oif`.
  DEPENDS:=+curl +jsonfilter +ip
  # openssl-util is optional (only the QUIC I1 mask generator needs it)
  PKGARCH:=all
endef

define Package/warp-healer/description
  Watches a Cloudflare WARP tunnel over AmneziaWG/WireGuard and, when it stops passing
  traffic or loses the checked hosts, re-picks the endpoint, port and obfuscation profile.
endef

define Package/warp-healer/conffiles
/etc/config/warp-healer
endef

define Package/warp-healer/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/etc/init.d $(1)/etc/hotplug.d/iface $(1)/etc/config $(1)/lib/upgrade/keep.d
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/rootfs/usr/bin/warp-healer $(1)/usr/bin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/rootfs/etc/init.d/warp-healer $(1)/etc/init.d/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/rootfs/etc/hotplug.d/iface/60-warp-healer $(1)/etc/hotplug.d/iface/
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/rootfs/etc/config/warp-healer $(1)/etc/config/
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/rootfs/lib/upgrade/keep.d/warp-healer $(1)/lib/upgrade/keep.d/
endef

define Package/warp-healer/preinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	# Capture enabled state before apk/opkg upgrade so a disabled service stays disabled.
	# On opkg upgrades prerm may have already written the marker before disabling S99warp-healer.
	if [ ! -f /tmp/warp-healer-was-enabled ] && [ -x /usr/bin/warp-healer ]; then
		if [ -x /etc/rc.d/S99warp-healer ]; then
			echo 1 > /tmp/warp-healer-was-enabled
		else
			echo 0 > /tmp/warp-healer-was-enabled
		fi
	fi
}
exit 0
endef

define Package/warp-healer/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	# an upgrade must not switch a service the user disabled back on
	was="$$(cat /tmp/warp-healer-was-enabled 2>/dev/null || echo 1)"
	rm -f /tmp/warp-healer-was-enabled /tmp/warp-healer-latest-version
	if [ "$$was" = "1" ]; then
		/etc/init.d/warp-healer enable
		/etc/init.d/warp-healer restart
	else
		rm -f /tmp/warp-healer-status.json
	fi
}
exit 0
endef

define Package/warp-healer/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	if [ -x /etc/rc.d/S99warp-healer ]; then
		echo 1 > /tmp/warp-healer-was-enabled
	else
		echo 0 > /tmp/warp-healer-was-enabled
	fi
	/etc/init.d/warp-healer stop
	/etc/init.d/warp-healer disable
}
exit 0
endef

define Package/warp-healer/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	[ ! -x /usr/bin/warp-healer ] && rm -f /tmp/warp-healer-was-enabled
}
exit 0
endef

define Package/luci-app-warp-healer
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI interface for WARP-Healer
  URL:=https://github.com/WIN4ig/WARP-Healer
  DEPENDS:=+warp-healer +luci-base
  PKGARCH:=all
endef

define Package/luci-app-warp-healer/description
  LuCI page for WARP-Healer: status, endpoint pool, last probes and manual actions.
endef

define Package/luci-app-warp-healer/install
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/warp-healer
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d $(1)/usr/share/rpcd/acl.d $(1)/usr/libexec/rpcd
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/rootfs/www/luci-static/resources/view/warp-healer/warp-healer.js $(1)/www/luci-static/resources/view/warp-healer/
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/rootfs/usr/share/luci/menu.d/luci-app-warp-healer.json $(1)/usr/share/luci/menu.d/
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/rootfs/usr/share/rpcd/acl.d/luci-app-warp-healer.json $(1)/usr/share/rpcd/acl.d/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/rootfs/usr/libexec/rpcd/warp-healer $(1)/usr/libexec/rpcd/
endef

define Package/luci-app-warp-healer/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache* 2>/dev/null
	rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
	# OpenWrt 24.10 rpcd reload (SIGHUP) can leak FDs and deadlock ubus sessions;
	# detach stop/start so installing from LuCI System->Software does not kill postinst mid-flight.
	(
		sleep 1
		/etc/init.d/rpcd stop 2>/dev/null || true
		_i=0
		while pidof rpcd >/dev/null 2>&1 && [ "$$_i" -lt 6 ]; do
			sleep 1
			_i=$$((_i + 1))
		done
		/etc/init.d/rpcd start 2>/dev/null || true
	) </dev/null >/dev/null 2>&1 &
}
exit 0
endef

define Package/luci-app-warp-healer/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache* 2>/dev/null
	rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
	(
		sleep 1
		/etc/init.d/rpcd stop 2>/dev/null || true
		_i=0
		while pidof rpcd >/dev/null 2>&1 && [ "$$_i" -lt 6 ]; do
			sleep 1
			_i=$$((_i + 1))
		done
		/etc/init.d/rpcd start 2>/dev/null || true
	) </dev/null >/dev/null 2>&1 &
}
exit 0
endef

define Package/luci-i18n-warp-healer-ru
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=9. Translations
  TITLE:=Russian translation for luci-app-warp-healer
  URL:=https://github.com/WIN4ig/WARP-Healer
  DEPENDS:=+luci-app-warp-healer
  PKGARCH:=all
endef

define Package/luci-i18n-warp-healer-ru/description
  Russian translation for the WARP-Healer LuCI interface.
endef

define Package/luci-i18n-warp-healer-ru/install
	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/i18n
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/rootfs/usr/lib/lua/luci/i18n/warp-healer.ru.lmo $(1)/usr/lib/lua/luci/i18n/
endef

define Package/luci-i18n-warp-healer-ru/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache* 2>/dev/null
	rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
}
exit 0
endef

define Package/luci-i18n-warp-healer-ru/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache* 2>/dev/null
	rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
}
exit 0
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./rootfs $(PKG_BUILD_DIR)/
endef

define Build/Compile
endef

$(eval $(call BuildPackage,warp-healer))
$(eval $(call BuildPackage,luci-app-warp-healer))
$(eval $(call BuildPackage,luci-i18n-warp-healer-ru))