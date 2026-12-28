# SPDX-License-Identifier: GPL-2.0-only
#
# China Mobile FXM6000 SPI-NAND variant (VID 0x01080281, V6.0):
#  - ZX279133 (dual Cortex-A53), 512 MiB DDR, 256 MiB SPI-NAND (Fudan Micro
#    FM25S01A) on &spifc (zte,zx279133-sfc).
#  - BootWeb unified-UBI layout: kernel2 (153.375 MiB @0x5c00000) is the
#    writable UBI (ubi0:kernel + ubi0:rootfs + ubi0:rootfs_data); bootweb
#    (2 MiB @0x0f600000) holds the ZX133 BootWeb recovery image. boot/
#    kernel0/kernel1/others/parameter tags/usercfg/middleware/wlan/
#    GN25L95_datas stay read-only (factory MAC/SN + optical/Wi-Fi calibration).
#  - FTTR downlink: ZX279201 companion switch + UX3361 BoB (i2c-gpio on p0-8/
#    p0-9); zte-fttrd + luci-app-zte-fttr expose the mini-OLT control plane.
#  - 1x 2.5G YT8821C (lan1) + 3x 1G GE PHYs + MT7916 Wi-Fi 6 + 1x USB 3.0.
define Device/cmcc_fxm6000_spinand
  $(Device/zte-xgpon-onu-nand-ubi)
  DEVICE_VENDOR := CMCC
  DEVICE_MODEL := FXM6000 SPI-NAND
  DEVICE_DTS := zx279133-cmcc-fxm6000-spinand
  KERNEL_SIZE := 16384k
  DEVICE_PACKAGES += \
	kmod-zte-zx279201 \
	kmod-mt7915e \
	kmod-mt7916-firmware \
	wpad-openssl \
	zte-wlan-caldata \
	zte-fttrd \
	luci-app-zte-fttr \
	$(ZTE_WIFI_MESH_PACKAGES)
  SUPPORTED_DEVICES := cmcc,fxm6000-spinand cmcc,fxm6000
endef
TARGET_DEVICES += cmcc_fxm6000_spinand
