# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Woffko

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-kea
PKG_VERSION:=0.17.1
PKG_RELEASE:=1

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Woffko

LUCI_TITLE:=LuCI support for ISC Kea DHCP server
LUCI_DESCRIPTION:=Web interface for the ISC Kea DHCPv4 and DHCPv6 servers: \
	service control, structured and raw configuration editors, and \
	dnsmasq static lease import.
LUCI_URL:=https://github.com/woffko/luci-app-kea
LUCI_MAINTAINER:=$(PKG_MAINTAINER)
LUCI_DEPENDS:=+luci-base +kea-uci +kea-lfc +ucode-mod-socket
LUCI_PKGARCH:=all

# The partner is told that this node no longer takes part, before the files
# are gone. opkg runs this for an upgrade too, apk does not.
define Package/luci-app-kea/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || [ "$$1" = "upgrade" ] || /usr/libexec/luci-app-kea/pair leave
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
