#!/bin/bash
#===============================================
# Description: DIY script
# File name: diy-script.sh
# Lisence: MIT
# Author: P3TERX
# Blog: https://p3terx.com
#===============================================

# --------------------------------------------------
# 步骤0: 清洗 .config（hardening，避免 missing separator）
# OpenWrt 在 prepare-tmpinfo 阶段把 .config 当作 Makefile include 解析；
# 若存在缺失前导 # 的 "xxx is not set" 行，make 会把 CONFIG_X 当成无分隔符
# 的 target 而报 “*** missing separator”。此处统一兜底修复，对干净配置无副作用。
# --------------------------------------------------
if [ -f .config ]; then
	echo "==> 清洗 .config：修复缺失前导 # 的 is not set 行"
	sed -i -E 's/^(CONFIG_[^ ]+ is not set)$/# \1/' .config
	# 去 CR / BOM / 行首尾空白 / 空行 / 行首 TAB
	sed -i -e 's/\r$//' -e '1s/^\xEF\xBB\xBF//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' .config
fi

# --------------------------------------------------
# 探测目标内核版本路径（版本自感知）
# istoreos-24.10 → 内核 6.6，target 下为 config-6.6 / patches-6.6；
# istoreos-25.12 → 内核 6.12，target 下为 config-6.12 / patches-6.12。
# 同一份源码树内数字版 config-*/patches-* 各只有一个，据此自动选取，
# 让本脚本同时适配 24.10 与 25.12 两条构建线，无需硬编码。
# --------------------------------------------------
RK_TARGET="target/linux/rockchip"
KCFG_FILE="$(ls ${RK_TARGET}/armv8/config-* 2>/dev/null | grep -E 'config-[0-9].*$' | head -1)"
KP_DIR="$(ls -d ${RK_TARGET}/patches-* 2>/dev/null | grep -E 'patches-[0-9].*$' | head -1)"
[ -n "$KCFG_FILE" ] || { echo "警告: 未探测到 config-* 内核配置，回退 config-6.6"; KCFG_FILE="${RK_TARGET}/armv8/config-6.6"; }
[ -n "$KP_DIR" ]  || { echo "警告: 未探测到 patches-* 内核补丁目录，回退 patches-6.6"; KP_DIR="${RK_TARGET}/patches-6.6"; }
echo "==> 内核配置: ${KCFG_FILE} / 补丁目录: ${KP_DIR}"

# 修改uhttpd配置文件，启用nginx
# sed -i "/.*uhttpd.*/d" .config
# sed -i '/.*\/etc\/init.d.*/d' package/network/services/uhttpd/Makefile
# sed -i '/.*.\/files\/uhttpd.init.*/d' package/network/services/uhttpd/Makefile
sed -i "s/:80/:81/g" package/network/services/uhttpd/files/uhttpd.config
sed -i "s/:443/:4443/g" package/network/services/uhttpd/files/uhttpd.config
cp -a $GITHUB_WORKSPACE/configfiles/etc/* package/base-files/files/etc/
# ls package/base-files/files/etc/

# --------------------------------------------------
# 规避 apk 文件归属冲突（25.12 关键差异）
# iStoreOS 25.12 起包管理器由 opkg 换成 apk：opkg 会静默让后装的包覆盖
# 同名文件，apk 遇到两个包声明同一路径会直接报错、package/install 失败：
#   ERROR: nginx-ssl-util: trying to overwrite etc/nginx/uci.conf.template
#          owned by base-files.
# 上面把 configfiles/etc 整体 cp 进 base-files，其中 nginx 的两个文件与 feed
# 包 nginx-ssl-util 自带的同名文件撞车（24.10 用 opkg 无碍，故这里只在 25.12 暴露）。
# 改放镜像级 files/ 叠加目录：它在所有包安装完成后整体覆盖进 rootfs，本身不是
# "包"，不产生归属冲突，同时保留我们的定制（user root / client_max_body_size 0 /
# 关闭请求缓冲 / 大 header 等）。24.10 走同一逻辑也无副作用。
# --------------------------------------------------
mkdir -p files/etc/nginx files/etc/config
if [ -f package/base-files/files/etc/nginx/uci.conf.template ]; then
	mv -f package/base-files/files/etc/nginx/uci.conf.template files/etc/nginx/uci.conf.template
	rmdir package/base-files/files/etc/nginx 2>/dev/null
	echo "==> nginx uci.conf.template：base-files 包 → 镜像 files/ 叠加（规避 apk 冲突）"
fi
if [ -f package/base-files/files/etc/config/nginx ]; then
	mv -f package/base-files/files/etc/config/nginx files/etc/config/nginx
	echo "==> nginx UCI 配置：base-files 包 → 镜像 files/ 叠加（规避 apk 冲突）"
fi

# K50S MAX init 脚本强制启用：避免 sysupgrade 保留配置时 /etc/rc.d/ 没同步
# 导致 k50s-r8125-enable / k50s-m2-enable 不执行
mkdir -p package/base-files/files/etc/rc.d
for script in k50s-fstab-guard k50s-r8125-enable k50s-m2-enable k50s-brcmfmac-fw; do
    [ -x "package/base-files/files/etc/init.d/$script" ] || continue
    start=$(sed -n 's/^START=\([0-9]*\).*/\1/p' package/base-files/files/etc/init.d/$script | head -n1)
    [ -n "$start" ] || continue
    ln -sf "../init.d/$script" "package/base-files/files/etc/rc.d/S${start}${script}"
done


# 追加自定义内核配置项（写入探测到的内核配置文件，兼容 6.6/6.12）
if [ -f "$KCFG_FILE" ]; then
	echo "CONFIG_PSI=y
CONFIG_KPROBES=y" >> "$KCFG_FILE"
	echo "==> 已向 ${KCFG_FILE} 追加 CONFIG_PSI / CONFIG_KPROBES"
else
	echo "警告: ${KCFG_FILE} 不存在，跳过内核配置追加"
fi


# 集成CPU性能跑分脚本
cp -f $GITHUB_WORKSPACE/configfiles/coremark/coremark-arm64 package/base-files/files/bin/coremark-arm64
cp -f $GITHUB_WORKSPACE/configfiles/coremark/coremark-arm64.sh package/base-files/files/bin/coremark.sh
chmod 755 package/base-files/files/bin/coremark-arm64
chmod 755 package/base-files/files/bin/coremark.sh


# iStoreOS-settings
git clone --depth=1 -b main https://github.com/xiaobao1980/istoreos-settings package/default-settings


# 定时限速插件
git clone --depth=1 https://github.com/sirpdboy/luci-app-eqosplus package/luci-app-eqosplus



# 增加nsy_g68-plus
echo -e "\\ndefine Device/nsy_g68-plus
\$(call Device/Legacy/rk3568,\$(1))
  DEVICE_VENDOR := NSY
  DEVICE_MODEL := G68
  DEVICE_DTS := rk3568/rk3568-nsy-g68-plus
  DEVICE_PACKAGES += kmod-nvme kmod-ata-ahci-dwc kmod-hwmon-pwmfan kmod-thermal kmod-switch-rtl8306 kmod-switch-rtl8366-smi kmod-switch-rtl8366rb kmod-switch-rtl8366s kmod-switch-rtl8367b swconfig kmod-swconfig kmod-r8169 kmod-mt7916-firmware
endef
TARGET_DEVICES += nsy_g68-plus" >> target/linux/rockchip/image/legacy.mk


# 增加nsy_g16-plus
echo -e "\\ndefine Device/nsy_g16-plus
\$(call Device/Legacy/rk3568,\$(1))
  DEVICE_VENDOR := NSY
  DEVICE_MODEL := G16
  DEVICE_DTS := rk3568/rk3568-nsy-g16-plus
  DEVICE_PACKAGES += kmod-nvme kmod-ata-ahci-dwc kmod-hwmon-pwmfan kmod-thermal kmod-switch-rtl8306 kmod-switch-rtl8366-smi kmod-switch-rtl8366rb kmod-switch-rtl8366s kmod-switch-rtl8367b swconfig kmod-swconfig kmod-r8169 kmod-mt7615-firmware
endef
TARGET_DEVICES += nsy_g16-plus" >> target/linux/rockchip/image/legacy.mk


# 增加bdy_g18-pro
echo -e "\\ndefine Device/bdy_g18-pro
\$(call Device/Legacy/rk3568,\$(1))
  DEVICE_VENDOR := BDY
  DEVICE_MODEL := G18
  DEVICE_DTS := rk3568/rk3568-bdy-g18-pro
  DEVICE_PACKAGES += kmod-nvme kmod-ata-ahci-dwc kmod-hwmon-pwmfan kmod-thermal kmod-switch-rtl8306 kmod-switch-rtl8366-smi kmod-switch-rtl8366rb kmod-switch-rtl8366s kmod-switch-rtl8367b swconfig kmod-swconfig kmod-r8169 kmod-mt7615-firmware
endef
TARGET_DEVICES += bdy_g18-pro" >> target/linux/rockchip/image/legacy.mk


# 复制 02_network 网络配置文件到 target/linux/rockchip/armv8/base-files/etc/board.d/ 目录下
cp -f $GITHUB_WORKSPACE/configfiles/02_network target/linux/rockchip/armv8/base-files/etc/board.d/02_network


# 加入初始化交换机脚本
cp -f $GITHUB_WORKSPACE/configfiles/swconfig_install package/base-files/files/etc/init.d/swconfig_install
chmod 755 package/base-files/files/etc/init.d/swconfig_install


# 集成 nsy_g68-plus WiFi驱动
mkdir -p package/base-files/files/lib/firmware/mediatek
cp -f $GITHUB_WORKSPACE/configfiles/WirelessDriver/mt7916_eeprom.bin package/base-files/files/lib/firmware/mediatek/mt7916_eeprom.bin
cp -f $GITHUB_WORKSPACE/configfiles/WirelessDriver/mt7916_eeprom_backup.bin package/base-files/files/lib/firmware/mediatek/mt7916_eeprom_backup.bin
cp -f $GITHUB_WORKSPACE/configfiles/opwifi package/base-files/files/etc/init.d/opwifi
chmod 755 package/base-files/files/etc/init.d/opwifi


# 电工大佬的rtl8367b驱动资源包，暂时使用这样替换
wget https://github.com/xiaobao1980/files/releases/download/files/rtl8367b.tar.gz
tar -xvf rtl8367b.tar.gz


# 复制dts设备树文件到指定目录下（目标目录不存在则跳过，兼容不同版本 dts 布局）
for soc in rk3568 rk3588; do
	dst="target/linux/rockchip/dts/${soc}"
	if [ -d "$GITHUB_WORKSPACE/configfiles/dts/${soc}" ] && [ -d "$dst" ]; then
		cp -a "$GITHUB_WORKSPACE/configfiles/dts/${soc}/"* "$dst/"
		echo "==> DTS 已复制: ${soc}"
	else
		echo "警告: 源或目标 DTS 目录缺失，跳过 ${soc}"
	fi
done


# ============================================================
# ROCEOS K50S / K50S MAX 适配
# K50S MAX 与 K50S 同 PCB（RK3568），直接复用 K50S 的 DTS/DTSI，
# 仅由 rk3568-roceos-k50s-max.dts 覆盖 model/compatible 生成独立 DTB。
# 三个 DTS 文件已放入 configfiles/dts/rk3568/，上面 cp 会自动进内核树。
# 设备定义追加到 legacy.mk（与 nsy/bdy 同一机制），用 Device/Legacy/rk3568。
#
# K50S 硬件 Console 口固定 115200，而 iStoreOS 默认 rk3568 引导链为
# 1500000，因此新增 U-Boot 变体 easepi-rk3568-uart2-115200 + 专用
# bootscript，使 DDR/U-Boot/内核三阶段统一 115200。
# ============================================================
echo "==================== ROCEOS K50S / K50S MAX 适配开始 ===================="

MK_FILE="target/linux/rockchip/image/legacy.mk"
UBOOT_MK="package/boot/uboot-rockchip/Makefile"
CONFIG_K50S_LINES=(
	"CONFIG_TARGET_DEVICE_rockchip_armv8_DEVICE_roceos_k50s=y"
	"CONFIG_TARGET_DEVICE_rockchip_armv8_DEVICE_roceos_k50s_max=y"
)

# --- 复制 K50S 专用 115200 U-Boot 文件与 bootscript ---
if [ -d "$GITHUB_WORKSPACE/configfiles/uboot-rockchip/src" ]; then
	cp -a "$GITHUB_WORKSPACE/configfiles/uboot-rockchip/src/"* package/boot/uboot-rockchip/src/
	echo "==> U-Boot 源码覆盖文件已复制"
fi
if [ -f "$GITHUB_WORKSPACE/configfiles/bootscript/rk3568-uart2-115200.bootscript" ]; then
	cp -f "$GITHUB_WORKSPACE/configfiles/bootscript/rk3568-uart2-115200.bootscript" target/linux/rockchip/image/legacy/
	echo "==> bootscript rk3568-uart2-115200 已复制"
fi

# --- K50S MAX: 内核补丁复制到探测到的 target patches-*（构建时 quilt 自动应用）---
# 990-dwc-pcie-extend-link-wait.patch: lane1 训练慢，等待窗口 ~1s -> ~10s。
# 992-pci-dw-rockchip-async-probe.patch: lane1 的 RTL8125 要等 pcie3x2
# （bifurcation 主控）打 PERST 脉冲后才可训练；同步 probe 下 pcie3x2 必然
# 在 pcie3x1 等待结束后才开始 → 永远训练不了。异步 probe 让两者并行。
# （base dtsi 重排序已放弃：istoreos 补丁系列前置状态漂移 + dtc 删除重建不换序）
# 补丁按内核版本分目录存放（patches-6.6 / patches-6.12 上下文不同，不可混用）：
# 依探测到的 KP_DIR 版本选源目录，缺对应目录时回退 patches-6.6。
KVER="${KP_DIR##*patches-}"
SRC_PATCH_DIR="$GITHUB_WORKSPACE/configfiles/patches-${KVER}"
[ -d "$SRC_PATCH_DIR" ] || SRC_PATCH_DIR="$GITHUB_WORKSPACE/configfiles/patches-6.6"
if [ -d "$SRC_PATCH_DIR" ]; then
	mkdir -p "$KP_DIR"
	cp -a "$SRC_PATCH_DIR/"* "$KP_DIR/"
	echo "==> K50S 内核补丁已复制到 ${KP_DIR}/（源: ${SRC_PATCH_DIR##*/}）"
fi

# --- 部署 rc.local（本 workflow 只跑 part1+part2，diy-part3 的 rc.local 拷贝不会执行）---
# rc.local 内含 K50S lane1 RTL8125 的运行期 rescan 兜底。
cp -f $GITHUB_WORKSPACE/configfiles/rc.local package/base-files/files/etc/rc.local
chmod 755 package/base-files/files/etc/rc.local
echo "==> rc.local 已部署"

# --- 在 uboot-rockchip/Makefile 注册新的 115200 变体 ---
# DDR(TPL) blob 及提供它的 trusted-firmware-a 包名随分支漂移，写死会导致
# 另一条线 binman 报 "No such file or directory: ..._v1.xx.bin"：
#   24.10（内核 6.6）  → v1.21 + trusted-firmware-a-rk3568-e25
#   25.12（内核 6.12） → v1.23 + trusted-firmware-a-rk3568-tpl-e25
# 依探测到的 KVER 选择，保持 24.10 路径完全不变。Tpl 与其 DEPENDS 的 TFA
# 变体必须成对（该 TFA 变体负责把对应 blob 安装进 STAGING_DIR_IMAGE）。
if [ "$KVER" = "6.12" ]; then
	K50S_TPL_BLOB="rk3568_ddr_1560MHz_uart2_m0_115200_v1.23.bin"
	K50S_TFA_DEP="trusted-firmware-a-rk3568-tpl-e25"
else
	K50S_TPL_BLOB="rk3568_ddr_1560MHz_uart2_m0_115200_v1.21.bin"
	K50S_TFA_DEP="trusted-firmware-a-rk3568-e25"
fi
echo "==> K50S U-Boot 变体: TPL=${K50S_TPL_BLOB} / DEPENDS=${K50S_TFA_DEP}"
if [ -f "$UBOOT_MK" ] && ! grep -q "U-Boot/easepi-rk3568-uart2-115200" "$UBOOT_MK"; then
	awk -v tpl="$K50S_TPL_BLOB" -v dep="$K50S_TFA_DEP" '
	/^define U-Boot\/easepi-rk3568-rk809$/ { in_block=1 }
	in_block && /^endef$/ {
		print
		print ""
		print "define U-Boot/easepi-rk3568-uart2-115200"
		print "  \$(U-Boot/rk3568/Default)"
		print "  NAME:=Easepi RK3568 UART2 115200"
		print "  TPL:=" tpl
		print "  DEPENDS:=+PACKAGE_u-boot-\$(1):" dep
		print "  UBOOT_CONFIG:=easepi-rk3568-uart2-115200"
		print "  DEFAULT:=y"
		print "endef"
		in_block=0
		next
	}
	{ print }
	' "$UBOOT_MK" > "$UBOOT_MK.tmp" && mv "$UBOOT_MK.tmp" "$UBOOT_MK"

	awk '/^  easepi-rk3568-rk809 \\$/{ print; print "  easepi-rk3568-uart2-115200 \\"; next }1' "$UBOOT_MK" > "$UBOOT_MK.tmp" && mv "$UBOOT_MK.tmp" "$UBOOT_MK"
	echo "==> uboot-rockchip/Makefile 已注册 easepi-rk3568-uart2-115200"
else
	echo "==> uboot-rockchip/Makefile 已存在 115200 变体或文件不存在，跳过"
fi

# --- legacy.mk 追加/刷新 K50S / K50S MAX 设备定义 ---
# 先删除旧定义（如有），再统一追加带 115200 U-Boot / bootscript 覆盖的新定义。
if [ -f "${MK_FILE}" ]; then
	sed -i '/^define Device\/roceos_k50s$/,/^TARGET_DEVICES += roceos_k50s$/d' "${MK_FILE}"
	sed -i '/^define Device\/roceos_k50s_max$/,/^TARGET_DEVICES += roceos_k50s_max$/d' "${MK_FILE}"

	cat >> "${MK_FILE}" << 'MK_EOF'

define Device/roceos_k50s
  $(call Device/Legacy/rk3568,$(1))
  DEVICE_VENDOR := ROCEOS
  DEVICE_MODEL := K50S
  SUPPORTED_DEVICES := roceos,k50s
  DEVICE_DTS := rk3568/rk3568-roceos-k50s
  UBOOT_DEVICE_NAME := easepi-rk3568-uart2-115200
  BOOT_SCRIPT := rk3568-uart2-115200
  DEVICE_PACKAGES += kmod-r8125 kmod-thermal kmod-hwmon-pwmfan kmod-usb-storage kmod-usb-storage-uas kmod-nvme kmod-ata-ahci kmod-brcmfmac brcmfmac-firmware-43455-sdio wpad-basic-mbedtls
endef
TARGET_DEVICES += roceos_k50s

define Device/roceos_k50s_max
  $(call Device/Legacy/rk3568,$(1))
  DEVICE_VENDOR := ROCEOS
  DEVICE_MODEL := K50S MAX
  SUPPORTED_DEVICES := roceos,k50s-max
  DEVICE_DTS := rk3568/rk3568-roceos-k50s-max
  UBOOT_DEVICE_NAME := easepi-rk3568-uart2-115200
  BOOT_SCRIPT := rk3568-uart2-115200
  DEVICE_PACKAGES += kmod-r8125 kmod-thermal kmod-hwmon-pwmfan kmod-usb-storage kmod-usb-storage-uas kmod-nvme kmod-ata-ahci kmod-brcmfmac brcmfmac-firmware-43455-sdio wpad-basic-mbedtls
endef
TARGET_DEVICES += roceos_k50s_max
MK_EOF
	echo "==> legacy.mk 已刷新 ROCEOS K50S / K50S MAX 设备定义（115200）"
else
	echo "警告: 未找到 ${MK_FILE}，跳过设备定义追加"
fi

# --- .config 追加设备选择 ---
for line in "${CONFIG_K50S_LINES[@]}"; do
	key=$(echo "$line" | cut -d= -f1)
	if ! grep -q "^${key}=y" .config 2>/dev/null; then
		echo "$line" >> .config
	fi
done
echo "==> .config 已更新 (ROCEOS K50S / K50S MAX)"

# --- K50S / K50S MAX: 板型专属 brcmfmac SDIO 固件软链（修复 brcmfmac43455-sdio.roceos,k50s-max.bin failed）---
# brcmfmac 只按 <chip>-sdio.<board>.bin 找固件；本板 compatible=roceos,k50s-max，
# 驱动只会请求 brcmfmac43455-sdio.roceos,k50s-max.bin。
# 而 brcmfmac-firmware-43455-sdio 提供的是通用 brcmfmac43455-sdio.bin（及 .clm_blob）。
# 在此预建板型专属软链，使首次启动 brcmfmac probe 即可命中（运行期再由 init 脚本兜底）。
mkdir -p package/base-files/files/lib/firmware/brcm
ln -sf brcmfmac43455-sdio.bin package/base-files/files/lib/firmware/brcm/brcmfmac43455-sdio.roceos,k50s-max.bin
ln -sf brcmfmac43455-sdio.clm_blob package/base-files/files/lib/firmware/brcm/brcmfmac43455-sdio.roceos,k50s-max.clm_blob
echo "==> 已预建 brcmfmac 板型专属固件软链 (roceos,k50s-max)"

# 板型专属 nvram（AP6255 / BCM43455 射频校准参数，取自 Armbian）
# 文件名须为 brcmfmac43455-sdio.roceos,k50s-max.txt，brcmfmac 据此请求板级 nvram。
# 已剔除 macaddr 行，改用模块 OTP 出厂唯一 MAC，避免多机同 MAC 冲突。
if [ -f "$GITHUB_WORKSPACE/configfiles/lib/firmware/brcm/brcmfmac43455-sdio.roceos,k50s-max.txt" ]; then
	cp -f "$GITHUB_WORKSPACE/configfiles/lib/firmware/brcm/brcmfmac43455-sdio.roceos,k50s-max.txt" package/base-files/files/lib/firmware/brcm/
	echo "==> 已烘焙 brcmfmac 板型专属 nvram (roceos,k50s-max.txt)"
fi

echo "==================== ROCEOS K50S / K50S MAX 适配完成 ===================="
# EmbedFire LubanCat 2N 适配 (RK3568 / RK809 PMIC / UART2@1.5M)
# 参考上游 LubanCatWrt (github.com/LubanCat/LubanCatWrt, v24.10 分支)
# rk3568-lubancat-2n.dts。硬件：2x GMAC(RK 内置 1G) + 2x RTL8125(PCIe 2.5G)
# + 板载 SATA0 + mini-PCIe(pcie2x1) + USB3.0 + HDMI in/out。
# 调试串口为 UART2 @ 1.5M（iStoreOS rk3568 默认波特率），故复用标准
# easepi-rk3568-rk809 U-Boot，无需另做 115200 变体；bootscript 也用 1500000。
# DTS 由上面的通用 cp 已进内核树，这里只补 bootscript 复制与 legacy.mk 设备定义。
# ============================================================
echo "==================== EmbedFire LubanCat 2N 适配开始 ===================="

MK_FILE="target/linux/rockchip/image/legacy.mk"

# --- 复制 LubanCat 2N 专用 1500000 bootscript ---
if [ -f "$GITHUB_WORKSPACE/configfiles/bootscript/rk3568-lubancat-2n.bootscript" ]; then
	cp -f "$GITHUB_WORKSPACE/configfiles/bootscript/rk3568-lubancat-2n.bootscript" target/linux/rockchip/image/legacy/
	echo "==> bootscript rk3568-lubancat-2n 已复制"
fi

# --- legacy.mk 追加 LubanCat 2N 设备定义 ---
if [ -f "${MK_FILE}" ]; then
	sed -i '/^define Device\/embedfire_lubancat-2n$/,/^TARGET_DEVICES += embedfire_lubancat-2n$/d' "${MK_FILE}"

	cat >> "${MK_FILE}" << 'MK_EOF'

define Device/embedfire_lubancat-2n
  $(call Device/Legacy/rk3568,$(1))
  DEVICE_VENDOR := EmbedFire
  DEVICE_MODEL := LubanCat-2N
  DEVICE_DTS := rk3568/rk3568-lubancat-2n
  UBOOT_DEVICE_NAME := easepi-rk3568-rk809
  BOOT_SCRIPT := rk3568-lubancat-2n
  DEVICE_PACKAGES += kmod-r8125 kmod-thermal kmod-hwmon-pwmfan kmod-usb-storage kmod-usb-storage-uas kmod-nvme kmod-ata-ahci kmod-brcmfmac brcmfmac-firmware-43455-sdio wpad-basic-mbedtls
endef
TARGET_DEVICES += embedfire_lubancat-2n
MK_EOF
	echo "==> legacy.mk 已追加 LubanCat 2N 设备定义"
else
	echo "警告: 未找到 ${MK_FILE}，跳过设备定义追加"
fi

# --- .config 追加设备选择 ---
# 注意：OpenWrt 机型 CONFIG 键保留连字符（与 friendlyarm_nanopi-r4s 一致），
# 设备定义为 embedfire_lubancat-2n，故此处必须用连字符，不能写成下划线。
if ! grep -q "^CONFIG_TARGET_DEVICE_rockchip_armv8_DEVICE_embedfire_lubancat-2n=y" .config 2>/dev/null; then
	echo "CONFIG_TARGET_DEVICE_rockchip_armv8_DEVICE_embedfire_lubancat-2n=y" >> .config
fi
echo "==> .config 已更新 (LubanCat 2N)"

echo "==================== EmbedFire LubanCat 2N 适配完成 ===================="
