#!/usr/bin/env bash
# TPC DOS TCPDiag native floppy builder, phase 2.
# Derived from the TPC mwbrowser 0.3 builder.

set -euo pipefail
export LC_ALL=C

VERSION="0.2.0"
PROJECT_NAME="TPC-DOS-TCPDiag"
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/BUILD"
CACHE_DIR="$BUILD_DIR/cache"
IMAGE_DIR="$BUILD_DIR/images"
SOURCES_FILE="$PROJECT_DIR/sources.conf"
FILES_FILE="$PROJECT_DIR/files.conf"
DEPENDENCIES_FILE="$PROJECT_DIR/dependencies.conf"
DISTFILES_DIR="$PROJECT_DIR/DISTFILES"
RESERVE=8192
REFRESH=ask
SIZES=(360 720 1200 1440)

PINS=()
FILE_ROWS=()
PAYLOAD_FILES=()

source "$PROJECT_DIR/lib/build/common.sh"

# -----------------------
# Functions
# -----------------------

# Function: usage
# Display the supported command line options.
usage () {
  cat <<'USAGE'
Usage: ./build.sh [--refresh | --no-refresh]
       ./build.sh --version
       ./build.sh --help

  --refresh      Download all source archives again without asking.
  --no-refresh   Reuse verified cached archives; download missing or invalid ones.
  --version      Display the builder version.
  --help         Display this help.

* Without a refresh option, asks to refresh already cached ZIP archives.
* All four floppy formats are built automatically.
USAGE
}

# Function: parse_args
# Parse command line options and reject incompatible flags.
# Parameters:
# - $@: Command line arguments
parse_args () {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --refresh)
        [ "$REFRESH" != no ] || die 'conflicting refresh options'
        REFRESH=yes
        ;;
      --no-refresh)
        [ "$REFRESH" != yes ] || die 'conflicting refresh options'
        REFRESH=no
        ;;
      --version)
        echo "TPC DOS TCPDiag builder $VERSION"
        exit 0
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown option: $1"
        ;;
    esac
    shift
  done
}

# Function: check_tools
# Check the host utilities required for a complete image build.
check_tools () {
  local tool

  for tool in curl unzip dd mktemp awk wc tr cp mformat mcopy mdir mmd shasum find tee; do
    command -v "$tool" >/dev/null || die "required tool missing: $tool"
  done
}

# Function: load_files
# Read the distribution file table and validate its upstream component IDs.
load_files () {
  local line file component member targets upx extra target
  local target_list

  [ -f "$FILES_FILE" ] || die "missing file table: $FILES_FILE"

  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in
      ''|\#*) continue ;;
    esac

    IFS='|' read -r file component member targets upx extra <<< "$line"
    [ -n "$file" ] && [ -n "$component" ] && [ -n "$targets" ] && [ -z "$extra" ] || die "invalid file row: $line"
    [[ "$file" != /* && "$file" != */ && "/$file/" != */../* && "/$file/" != */./* ]] || die "invalid destination: $file"
    case "$upx" in
      yes|no) ;;
      *) die "invalid UPX flag: $file" ;;
    esac

    IFS=, read -r -a target_list <<< "$targets"
    for target in "${target_list[@]}"; do
      case "$target" in
        boot|runtime|net) ;;
        *) die "invalid build target: $target ($file)" ;;
      esac
    done

    if [ "$component" != dist ]; then
      archive_name "$component" >/dev/null || die "missing source component: $component"
    fi
    FILE_ROWS+=("$line")
  done < "$FILES_FILE"

  [ "${#FILE_ROWS[@]}" -gt 0 ] || die "empty file table: $FILES_FILE"
}

# Function: prepare_payload
# Assemble the selected edition from the central distribution file table.
# Populate the file list used for image creation.
# Parameters:
# - $1: Payload directory
# - $2: Floppy format in KiB
# - $3 onwards: Target groups to include
prepare_payload () {
  local payload="$1" format="$2"
  local row file component member targets upx dest out target selected
  shift 2

  PAYLOAD_FILES=()
  mkdir -p "$payload"

  for row in "${FILE_ROWS[@]}"; do
    IFS='|' read -r file component member targets upx <<< "$row"

    # the 360k dist gets SVARcom instead of FreeCOM
    if [ "$file" = COMMAND.COM ] && [ "$format" = 360 ]; then
      component=svarcom
      member=COMMAND.COM
    fi

    selected=no
    for target in "$@"; do
      if [[ ",$targets," == *",$target,"* ]]; then
        selected=yes
        break
      fi
    done
    [ "$selected" = yes ] || continue

    dest="$file"
    out="$payload/$dest"
    [ ! -e "$out" ] || die "duplicate destination: $dest ($format)"
    mkdir -p "${out%/*}"

    if [ "$component" = dist ]; then
      copy_distfile "$file" "$out" "$format"
    else
      extract "$component" "${member:-${file##*/}}" "$out"
    fi

    PAYLOAD_FILES+=("$dest")
  done

  [ "${#PAYLOAD_FILES[@]}" -gt 0 ] || die "no files selected for $format"
}

# Function: make_image
# Format a staged floppy, copy its payload and check the actual free space.
# Return 1 if the payload cannot fit while retaining the runtime reserve.
# Other failures stop the build.
# Parameters:
# - $1: Payload directory
# - $2: Size in KiB
# - $3: Disk number
# - $4: Volume label
# - $5: Bootable (yes/no)
# - $6 onwards: Payload filenames
make_image () {
  local payload="$1" size="$2" number="$3" label="$4" boot="$5"
  local img file sub_dir actual n
  shift 5

  img="$OUTPUT_DIR/$size/${size}_${number}.img"
  mkdir -p "$OUTPUT_DIR/$size" || die "cannot create output directory: $size"
  rm -f "$img" || die "cannot remove staged image: $img"

  if [ "$boot" = yes ]; then
    mformat -i "$img" -C -f "$size" -B "$STAGE_DIR/boot.bin" -v "$label" :: || die "cannot format $img"
  else
    mformat -i "$img" -C -f "$size" -v "$label" :: || die "cannot format $img"
  fi

  # Create the staged directory tree, including any new application directories.
  find "$payload" -mindepth 1 -type d | while IFS= read -r sub_dir; do
    sub_dir="${sub_dir#"$payload/"}"
    mmd -i "$img" "::$sub_dir" || die "cannot create directory $sub_dir in $img"
  done || die "cannot create directory tree in $img"

  # Check actual free space before copying each file, so unrelated copy
  # errors cannot be mistaken for insufficient floppy capacity.
  actual="$(free_bytes "$img")" || die "cannot determine free space: ${img##*/}"
  for file in "$@"; do
    n="$(bytes "$payload/$file")" || die "cannot read file size: $file"
    if [ "$actual" -lt "$((n + RESERVE))" ]; then
      echo "Insufficient space for $file (reserve $RESERVE bytes): ${img##*/}"
      return 1
    fi
    mcopy -i "$img" "$payload/$file" "::$file" || die "cannot copy $file to $img"
    actual="$(free_bytes "$img")" || die "cannot determine free space: ${img##*/}"
  done

  [ "$(bytes "$img")" = "$((size * 1024))" ] || die "wrong image size: ${img##*/}"
  if [ "$actual" -lt "$RESERVE" ]; then
    echo "Runtime reserve not met: ${img##*/}"
    return 1
  fi

}

# Function: finish_image
# Write the manifest and report after all files have been added.
finish_image () {
  local payload="$1" size="$2" number="$3" boot="$4"
  local img="$OUTPUT_DIR/$size/${size}_${number}.img" actual
  shift 4

  actual="$(free_bytes "$img")" || die "cannot determine free space: ${img##*/}"
  write_manifest "$payload" "$img" "$size" "$boot" "$actual" "$@" || die "cannot write manifest: $img"
  {
    echo
    echo "$size KiB payload (bytes):"
    report_payload "$payload" "$@"
    echo "format: ${img##*/} ($size KiB)"
    mdir -i "$img" :: || die "cannot list image: $img"
  } | tee -a "$img.manifest.txt" || die "cannot write image report: $img"
}

# Function: generate_nic_menu
# Generate LOADNIC.BAT from the driver-to-disk mapping.
generate_nic_menu () {
  {
    cat <<'EOF'
@ECHO OFF
CLS
ECHO Select network adapter:
ECHO.
EOF

    awk -F'|' '
      { adapter[++n] = $1; disk[n] = $2 }

      END {
        keys = "123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        if (n > length(keys)) exit 1

        half = int((n + 1) / 2)

        for (i = 1; i <= half; i++) {
          left = sprintf("%s) %s (disk %s)", substr(keys,i,1), adapter[i], disk[i])
          j = i + half
          right = j <= n ? sprintf("%s) %s (disk %s)", substr(keys,j,1), adapter[j], disk[j]) : ""
          printf "ECHO %-35s%s\n", left, right
        }

        print "ECHO."
        print "ECHO 0) Cancel"
        print "CHOICE /C:" substr(keys,1,n) "0 /N \"Select adapter: \""
        print "IF ERRORLEVEL " (n+1) " GOTO CANCEL"

        for (i = n; i >= 1; i--)
          print "IF ERRORLEVEL " i " GOTO NIC" i

        print "GOTO CANCEL"

        for (i = 1; i <= n; i++) {
          printf ":NIC%d\nSET NICDIR=%s\nSET NICDISK=%s\nGOTO SWITCH\n",
                 i, adapter[i], disk[i]
        }
      }
    ' "$1"

    cat <<'EOF'
:SWITCH
IF EXIST A:\NIC\%NICDIR%\NUL GOTO FOUND
ECHO Insert DOS_TCPIP_%NICDISK% into drive A:
PAUSE
GOTO SWITCH

:FOUND
A:
CD \NIC\%NICDIR%
IF NOT EXIST AUTOLOAD.BAT GOTO DRVSHELL
CHOICE /C:YN /T:Y,5 "Run AUTOLOAD.BAT? (Y, default in 5) "
IF ERRORLEVEL 2 GOTO DRVSHELL
CALL AUTOLOAD.BAT
GOTO DONE

:DRVSHELL
CLS
ECHO Load the NIC driver yourself from the shell.
ECHO.
ECHO Run existing AUTOLOAD.BAT, if it exists, e.g.:
ECHO.
ECHO   \NIC\NE2000\AUTOLOAD.BAT
ECHO.
ECHO Or load the driver manually, e.g.:
ECHO.
ECHO   \NIC\NE2000\NE2000 %PACKETINT% %NETIRQ% %NETIOADDR%
ECHO.
ECHO You may also use the preset environment variables:
ECHO.
ECHO   PACKETINT   - Packet driver interrupt
ECHO   NETIRQ      - NIC IRQ
ECHO   NETIOADDR   - NIC I/O base address
ECHO.
ECHO   \NIC\NE2000\NE2000 %%PACKETINT%% %%NETIRQ%% %%NETIOADDR%%
ECHO.
ECHO Then type 'exit' to resume.
ECHO.
COMMAND /K CD \NIC\%NICDIR%

:DONE
A:
CD \
SET NICDIR=
SET NICDISK=
FIND "@ECHO OFF" A:\RUNTIME\LOADNIC.BAT >NUL
GOTO END

:CANCEL
FIND "CANCEL" <NUL >NUL

:END
EOF
  } | awk '{printf "%s\r\n", $0}' > "$2"
}

# Function: record_image
# Preserve the payload list until the generated menu is finalised.
record_image () {
  local size="$1" number="$2"
  shift 2
  printf '%s\n' "$@" > "$STAGE_DIR/payload-$size-$number.files"
}

# Function: install_nic_menu
# Replace the sizing placeholder and produce the final image manifests.
# Function: install_nic_menu
# Install the generated menu and produce the final image manifests.
install_nic_menu () {
  local size="$1" list number payload img boot file
  local files

  generate_nic_menu "$NIC_MAP" "$NIC_MENU"

  for list in "$STAGE_DIR/payload-$size-"*.files; do
    number="${list##*-}"
    number="${number%.files}"
    payload="$STAGE_DIR/payload-$size-$number"
    img="$OUTPUT_DIR/$size/${size}_${number}.img"
    boot=no
    [ "$number" != 1 ] || boot=yes

    cp "$NIC_MENU" "$payload/RUNTIME/LOADNIC.BAT"
    mcopy -i "$img" "$NIC_MENU" ::RUNTIME/LOADNIC.BAT

    files=()
    while IFS= read -r file; do
      files+=("$file")
    done < "$list"

    files+=("RUNTIME/LOADNIC.BAT")
    finish_image "$payload" "$size" "$number" "$boot" "${files[@]}"
  done
}

# Function: try_driver
# Try a complete driver directory and its dependencies on a temporary copy of the floppy.
# Keep the original image unchanged if the directory does not fit.
try_driver () {
  local payload="$1" img="$2" driver="$3" dependencies="$4"
  local trial="$STAGE_DIR/nic-trial.img" output actual dependency common=no

  cp "$img" "$trial" || die "cannot copy $img"

  if [ ! -d "$payload/NIC" ]; then
    mmd -i "$trial" ::NIC || die "cannot create NIC directory"
  fi

  if ! output="$(mcopy -s -i "$trial" "$driver" ::NIC/ 2>&1)"; then
    case "$output" in
      *"Disk full"*) return 1 ;;
      *) die "cannot copy $driver: $output" ;;
    esac
  fi

  actual="$(free_bytes "$trial")" || die "cannot determine free space: $trial"
  [ "$actual" -ge "$RESERVE" ] || return 1

  # Add only dependencies that are not already on this floppy.
  if [ -d "$payload/NIC/COMMON" ]; then
    common=yes
  fi
  while IFS= read -r dependency; do
    [ -n "$dependency" ] || continue
    [ ! -d "$payload/NIC/COMMON/$dependency" ] || continue
    [ -d "$DISTFILES_DIR/NIC/COMMON/$dependency" ] || die "missing dependency: $dependency (${driver##*/})"

    if [ "$common" = no ]; then
      mmd -i "$trial" ::NIC/COMMON || die "cannot create COMMON directory"
      common=yes
    fi

    if ! output="$(mcopy -s -i "$trial" "$DISTFILES_DIR/NIC/COMMON/$dependency" ::NIC/COMMON/ 2>&1)"; then
      case "$output" in
        *"Disk full"*) return 1 ;;
        *) die "cannot copy dependency $dependency: $output" ;;
      esac
    fi

    actual="$(free_bytes "$trial")" || die "cannot determine free space: $trial"
    [ "$actual" -ge "$RESERVE" ] || return 1
  done <<< "$dependencies"

  mv -f "$trial" "$img" || die "cannot update $img"
}

# Function: build_driver_disks
# Add complete driver directories in alphabetical order.
# Start a new floppy with runtime files when the next driver does not fit.
build_driver_disks () {
  local payload="$1" size="$2" number="$3" boot="$4"
  local img driver file dependency dependencies

  while IFS= read -r driver; do
    img="$OUTPUT_DIR/$size/${size}_${number}.img"
    dependencies="$(awk -F: -v adapter="${driver##*/}" '$1 == adapter {sub(/\r$/, "", $2); gsub(/,/, "\n", $2); print $2}' "$DEPENDENCIES_FILE" | sort -u)"

    if ! try_driver "$payload" "$img" "$driver" "$dependencies"; then
      if [ "$boot" = no ] && [ ! -d "$payload/NIC" ]; then
        die "driver ${driver##*/} does not fit an empty $size KiB driver disk"
      fi

      record_image "$size" "$number" "${PAYLOAD_FILES[@]}"

      number=$((number + 1))
      boot=no
      payload="$STAGE_DIR/payload-$size-$number"
      prepare_payload "$payload" "$size" runtime
      make_image "$payload" "$size" "$number" "DOS_TCPIP_$number" no "${PAYLOAD_FILES[@]}" || die "runtime does not fit $size KiB"

      img="$OUTPUT_DIR/$size/${size}_${number}.img"
      try_driver "$payload" "$img" "$driver" "$dependencies" || die "driver ${driver##*/} does not fit an empty $size KiB driver disk"
    fi

    # Keep the files in the payload for the existing per-image manifest.
    mkdir -p "$payload/NIC"
    cp -R "$driver" "$payload/NIC/"
    while IFS= read -r file; do
      PAYLOAD_FILES+=("${file#"$payload/"}")
    done < <(find "$payload/NIC/${driver##*/}" -type f | sort)

    # Record newly added shared directories in the same payload and manifest.
    while IFS= read -r dependency; do
      [ -n "$dependency" ] || continue
      [ ! -d "$payload/NIC/COMMON/$dependency" ] || continue
      mkdir -p "$payload/NIC/COMMON"
      cp -R "$DISTFILES_DIR/NIC/COMMON/$dependency" "$payload/NIC/COMMON/"
      while IFS= read -r file; do
        PAYLOAD_FILES+=("${file#"$payload/"}")
      done < <(find "$payload/NIC/COMMON/$dependency" -type f | sort)
    done <<< "$dependencies"

    printf '%s|%s\n' "${driver##*/}" "$number" >> "$NIC_MAP"
    echo "NIC: ${driver##*/} -> $size KiB disk $number"
  done < <(find "$DISTFILES_DIR/NIC" -mindepth 1 -maxdepth 1 -type d -not -name COMMON | sort)

  record_image "$size" "$number" "${PAYLOAD_FILES[@]}"
}

# Function: build_images
# Build all four floppy formats from the file table and NIC directories.
build_images () {
  local payload size number boot driver

  [ -d "$DISTFILES_DIR/NIC" ] || die "missing driver directory: $DISTFILES_DIR/NIC"
  [ -f "$DEPENDENCIES_FILE" ] || die "missing dependency table: $DEPENDENCIES_FILE"

  for size in "${SIZES[@]}"; do
    NIC_MAP="$STAGE_DIR/nic-$size.txt"
    NIC_MENU="$STAGE_DIR/LOADNIC.BAT"
    : > "$NIC_MAP"

    number=1
    boot=yes
    payload="$STAGE_DIR/payload-$size-1"

    if [ "$size" = 360 ]; then
      prepare_payload "$payload" "$size" boot runtime
    else
      prepare_payload "$payload" "$size" boot runtime net
    fi

    make_image "$payload" "$size" 1 DOS_TCPIP_1 yes "${PAYLOAD_FILES[@]}" || die "disk 1 payload does not fit $size KiB"

    case "$size" in
      360)
        record_image "$size" 1 "${PAYLOAD_FILES[@]}"
        payload="$STAGE_DIR/payload-$size-2"
        prepare_payload "$payload" "$size" runtime net
        make_image "$payload" "$size" 2 DOS_TCPIP_2 no "${PAYLOAD_FILES[@]}" || die "disk 2 payload does not fit $size KiB"
        record_image "$size" 2 "${PAYLOAD_FILES[@]}"
        number=3
        ;;
      720)
        record_image "$size" 1 "${PAYLOAD_FILES[@]}"
        number=2
        ;;
    esac

    if [ "$number" -ne 1 ]; then
      boot=no
      payload="$STAGE_DIR/payload-$size-$number"
      prepare_payload "$payload" "$size" runtime
      make_image "$payload" "$size" "$number" "DOS_TCPIP_$number" no "${PAYLOAD_FILES[@]}" || die "runtime does not fit $size KiB"
    fi

    build_driver_disks "$payload" "$size" "$number" "$boot"
    install_nic_menu "$size"
  done
}

# -----------------------
# Init
# -----------------------

parse_args "$@"
check_tools

mkdir -p "$CACHE_DIR"
STAGE_DIR="$(mktemp -d "$BUILD_DIR/stage.XXXXXX")"
trap exit_function EXIT

OUTPUT_DIR="$STAGE_DIR/out"
ARCHIVE_MANIFEST_FILE="$STAGE_DIR/archives.manifest.txt"

mkdir -p "$OUTPUT_DIR"

# -----------------------
# Main
# -----------------------

load_sources
load_files
fetch_sources
prepare_archive_manifest
prepare_boot_sector

build_images
publish_images

echo "Images and manifests: $IMAGE_DIR"
