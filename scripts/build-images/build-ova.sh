#!/usr/bin/env bash
# build-ova.sh - Package a patched x86_64 eBlocker .img into a VirtualBox/Proxmox-compatible .ova appliance.
#
# Usage:
#   ./scripts/build-images/build-ova.sh \
#     --input <patched-bios.img> \
#     --output <eBlockerVM.ova> \
#     [--vm-name eBlockerOS-4-Integrated]

set -euo pipefail

INPUT_IMG=""
OUTPUT_OVA=""
VM_NAME="eBlockerOS-4-Integrated"
WORK_DIR=""

usage() {
  echo "Usage: $0 --input <patched.img> --output <output.ova> [--vm-name <name>]" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --input) INPUT_IMG="$2"; shift 2 ;;
    --output) OUTPUT_OVA="$2"; shift 2 ;;
    --vm-name) VM_NAME="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

[[ -f "$INPUT_IMG" ]] || { echo "ERROR: Input image not found: $INPUT_IMG" >&2; exit 1; }
[[ -n "$OUTPUT_OVA" ]] || usage
command -v qemu-img >/dev/null 2>&1 || { echo "ERROR: qemu-img is required (install qemu-utils)." >&2; exit 1; }

cleanup() {
  [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]] && rm -rf "$WORK_DIR"
}
trap cleanup EXIT

WORK_DIR="$(mktemp -d /tmp/eblocker-ova.XXXXXX)"
mkdir -p "$(dirname "$OUTPUT_OVA")"
OUTPUT_OVA="$(cd "$(dirname "$OUTPUT_OVA")" && pwd)/$(basename "$OUTPUT_OVA")"

RAW_IMG="$INPUT_IMG"
if [[ "$INPUT_IMG" == *.xz ]]; then
  RAW_IMG="$WORK_DIR/disk.img"
  echo "==> Decompressing $INPUT_IMG..."
  xzcat "$INPUT_IMG" > "$RAW_IMG"
fi

VMDK_NAME="${VM_NAME}-disk001.vmdk"
OVF_NAME="${VM_NAME}.ovf"
MF_NAME="${VM_NAME}.mf"

RAW_BYTES="$(stat -c%s "$RAW_IMG")"

echo "==> Converting raw disk image ($RAW_BYTES bytes) to streamOptimized VMDK..."
qemu-img convert -f raw -O vmdk -o subformat=streamOptimized "$RAW_IMG" "$WORK_DIR/$VMDK_NAME"
VMDK_BYTES="$(stat -c%s "$WORK_DIR/$VMDK_NAME")"

echo "==> Generating OVF descriptor ($OVF_NAME)..."
cat > "$WORK_DIR/$OVF_NAME" <<EOF
<?xml version="1.0"?>
<Envelope ovf:version="1.0" xml:lang="en-US"
  xmlns="http://schemas.dmtf.org/ovf/envelope/1"
  xmlns:ovf="http://schemas.dmtf.org/ovf/envelope/1"
  xmlns:rasd="http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_ResourceAllocationSettingData"
  xmlns:vssd="http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_VirtualSystemSettingData"
  xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
  xmlns:vbox="http://www.virtualbox.org/ovf/machine">
  <References>
    <File ovf:id="file1" ovf:href="${VMDK_NAME}" ovf:size="${VMDK_BYTES}"/>
  </References>
  <DiskSection>
    <Info>List of the virtual disks used in the package</Info>
    <Disk ovf:capacity="${RAW_BYTES}" ovf:capacityAllocationUnits="byte" ovf:diskId="vmdisk1" ovf:fileRef="file1" ovf:format="http://www.vmware.com/interfaces/specifications/vmdk.html#streamOptimized"/>
  </DiskSection>
  <NetworkSection>
    <Info>Logical networks used in the package</Info>
    <Network ovf:name="Bridged">
      <Description>Bridged network adapter for eBlocker LAN access</Description>
    </Network>
  </NetworkSection>
  <VirtualSystem ovf:id="${VM_NAME}">
    <Info>A virtual machine</Info>
    <Name>${VM_NAME}</Name>
    <OperatingSystemSection ovf:id="96">
      <Info>The kind of installed guest operating system</Info>
      <Description>Debian_64</Description>
    </OperatingSystemSection>
    <VirtualHardwareSection>
      <Info>Virtual hardware requirements for a virtual machine</Info>
      <System>
        <vssd:ElementName>Virtual Hardware Family</vssd:ElementName>
        <vssd:InstanceID>0</vssd:InstanceID>
        <vssd:VirtualSystemIdentifier>${VM_NAME}</vssd:VirtualSystemIdentifier>
        <vssd:VirtualSystemType>virtualbox-2.2</vssd:VirtualSystemType>
      </System>
      <Item>
        <rasd:Caption>2 virtual CPU</rasd:Caption>
        <rasd:Description>Number of virtual CPUs</rasd:Description>
        <rasd:ElementName>2 virtual CPU</rasd:ElementName>
        <rasd:InstanceID>1</rasd:InstanceID>
        <rasd:ResourceType>3</rasd:ResourceType>
        <rasd:VirtualQuantity>2</rasd:VirtualQuantity>
      </Item>
      <Item>
        <rasd:AllocationUnits>MegaBytes</rasd:AllocationUnits>
        <rasd:Caption>2048 MB of memory</rasd:Caption>
        <rasd:Description>Memory Size</rasd:Description>
        <rasd:ElementName>2048 MB of memory</rasd:ElementName>
        <rasd:InstanceID>2</rasd:InstanceID>
        <rasd:ResourceType>4</rasd:ResourceType>
        <rasd:VirtualQuantity>2048</rasd:VirtualQuantity>
      </Item>
      <Item>
        <rasd:Address>0</rasd:Address>
        <rasd:Caption>sataController0</rasd:Caption>
        <rasd:Description>SATA Controller</rasd:Description>
        <rasd:ElementName>sataController0</rasd:ElementName>
        <rasd:InstanceID>3</rasd:InstanceID>
        <rasd:ResourceSubType>AHCI</rasd:ResourceSubType>
        <rasd:ResourceType>20</rasd:ResourceType>
      </Item>
      <Item>
        <rasd:AddressOnParent>0</rasd:AddressOnParent>
        <rasd:Caption>disk1</rasd:Caption>
        <rasd:Description>Disk Image</rasd:Description>
        <rasd:ElementName>disk1</rasd:ElementName>
        <rasd:HostResource>/disk/vmdisk1</rasd:HostResource>
        <rasd:InstanceID>4</rasd:InstanceID>
        <rasd:Parent>3</rasd:Parent>
        <rasd:ResourceType>17</rasd:ResourceType>
      </Item>
      <Item>
        <rasd:AutomaticAllocation>true</rasd:AutomaticAllocation>
        <rasd:Caption>Ethernet adapter on 'Bridged'</rasd:Caption>
        <rasd:Connection>Bridged</rasd:Connection>
        <rasd:ElementName>Ethernet adapter on 'Bridged'</rasd:ElementName>
        <rasd:InstanceID>5</rasd:InstanceID>
        <rasd:ResourceSubType>E1000</rasd:ResourceSubType>
        <rasd:ResourceType>10</rasd:ResourceType>
      </Item>
    </VirtualHardwareSection>
  </VirtualSystem>
</Envelope>
EOF

echo "==> Generating SHA-256 manifest ($MF_NAME)..."
(
  cd "$WORK_DIR"
  OVF_SHA="$(sha256sum "$OVF_NAME" | awk '{print $1}')"
  VMDK_SHA="$(sha256sum "$VMDK_NAME" | awk '{print $1}')"
  cat > "$MF_NAME" <<MF
SHA256(${OVF_NAME})= ${OVF_SHA}
SHA256(${VMDK_NAME})= ${VMDK_SHA}
MF
  # OVA requires .ovf as the first tar member (ustar format)
  tar -cf "$OUTPUT_OVA" --format=ustar "$OVF_NAME" "$MF_NAME" "$VMDK_NAME"
)

sha256sum "$OUTPUT_OVA" > "${OUTPUT_OVA}.sha256"
echo "==> OVA appliance ready: $OUTPUT_OVA ($(du -h "$OUTPUT_OVA" | cut -f1))"
