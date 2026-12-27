# Common functions for TPC's various DOS build scripts.
# This is shared accross projects.

# Caller contract for distribution builders:
# Bash 3.2 or newer, set -euo pipefail, export LC_ALL=C.
#
# Project configuration:
#   PROJECT_NAME, VERSION, RESERVE (bytes)
#
# Optional build option overrides (defaults below):
#   REFRESH, CLEAN_METADATA (ask/yes/no)
#   UPX_MODE (YES/NO/SELECT)
#   UPX_SELECTION (format array for SELECT; empty selects none)
#   BUILD_HFE, BUILD_KRYOFLUX (yes/no)
#
# Directory and configuration paths:
#   PROJECT_DIR, BUILD_DIR, CACHE_DIR, IMAGE_DIR, DISTFILES_DIR
#   SOURCES_FILE, FILES_FILE
#
# Caller-initialized arrays:
#   PINS=(), FILE_ROWS=()
#
# Set during workspace initialization:
#   STAGE_DIR, OUTPUT_DIR, ARCHIVE_MANIFEST_FILE
#
# Library-managed variables:
#   UPX, PAYLOAD_FILES, PAYLOAD_TARGETS, SELECTED_FILES

BUILD_LIB_COMMON__VER="0.3.0"

# Default build options.
# Callers may override these before sourcing common.sh.
REFRESH="${REFRESH:-ask}"
UPX_MODE="${UPX_MODE:-YES}"
declare -p UPX_SELECTION >/dev/null 2>&1 || UPX_SELECTION=()
CLEAN_METADATA="${CLEAN_METADATA:-ask}"
BUILD_HFE="${BUILD_HFE:-no}"
BUILD_KRYOFLUX="${BUILD_KRYOFLUX:-no}"

# Function: die
# Print a fatal error and stop the build.
# Parameters:
# - $*: Error message
die () {
  echo "ERROR: $*" >&2
  exit 1
}

# Function: usage
# Display the supported command line options.
usage () {
  cat <<'USAGE'
Usage: ./build.sh [--refresh | --no-refresh] [--disable-upx | --enable-upx]
                  [--clean-metadata | --no-clean-metadata]
                  [--build-hfe] [--build-kryoflux]
       ./build.sh --version
       ./build.sh --help

  --refresh            Download all source archives again without asking.
  --no-refresh         Reuse verified cached archives; download missing or invalid ones.
  --disable-upx        Leave the original executables as supplied.
  --enable-upx         Compress marked executables for all builds.
  --clean-metadata     Delete macOS metadata files without asking.
  --no-clean-metadata  Abort if macOS metadata files are found.
  --build-hfe          Also create HxC HFE images.
  --build-kryoflux     Also create KryoFlux stream files.
  --version            Display the builder version.
  --help               Display this help.

* By default, asks to refresh already cached ZIP archives.
* By default, asks before deleting macOS metadata files.
USAGE
}

# Function: parse_args
# Parse command line options and reject incompatible flags.
# Parameters:
# - $@: Command line arguments
parse_args () {
  local refresh_option="" upx_option="" metadata_option=""

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --refresh)
        [ "$refresh_option" != no ] || die 'conflicting refresh options'
        refresh_option=yes
        REFRESH=yes
        ;;
      --no-refresh)
        [ "$refresh_option" != yes ] || die 'conflicting refresh options'
        refresh_option=no
        REFRESH=no
        ;;
      --disable-upx)
        [ "$upx_option" != YES ] || die 'conflicting UPX options'
        upx_option=NO
        UPX_MODE=NO
        ;;
      --enable-upx)
        [ "$upx_option" != NO ] || die 'conflicting UPX options'
        upx_option=YES
        UPX_MODE=YES
        ;;
      --clean-metadata)
        [ "$metadata_option" != no ] || die 'conflicting metadata options'
        metadata_option=yes
        CLEAN_METADATA=yes
        ;;
      --no-clean-metadata)
        [ "$metadata_option" != yes ] || die 'conflicting metadata options'
        metadata_option=no
        CLEAN_METADATA=no
        ;;
      --build-hfe)
        BUILD_HFE=yes
        ;;
      --build-kryoflux)
        BUILD_KRYOFLUX=yes
        ;;
      --version)
        echo "$PROJECT_NAME $VERSION"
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
# Parameters:
# - $@: Additional required utilities
check_tools () {
  local tool

  for tool in curl unzip dd mktemp awk wc tr cp mformat mcopy mdir shasum tee deark find gw "$@"; do
    command -v "$tool" >/dev/null || die "required tool missing: $tool"
  done
  UPX="$(command -v upx || command -v upx-ucl)" || die "required tool missing: upx"
}

# Function: check_metadata
# Check for macOS metadata files outside the Git and build directories.
# Ask before removing them unless overridden.
check_metadata () {
  local file answer scanned=no
  local files=()

  # Use an empty record to confirm that find completed successfully.
  while IFS= read -r -d '' file; do
    if [ -z "$file" ]; then
      scanned=yes
      break
    fi
    files+=("$PROJECT_DIR/${file#./}")
  done < <(
    cd "$PROJECT_DIR" &&
    find . \( -path './.git' -o -path "./${BUILD_DIR#"$PROJECT_DIR/"}" \) -prune -o \
      -type f \( -name '.DS_Store' -o -name '._*' \) -print0 &&
    printf '\0'
  )
  [ "$scanned" = yes ] || die 'cannot scan project for metadata files'
  [ "${files[0]+yes}" = yes ] || return 0

  if [ "$CLEAN_METADATA" != yes ]; then
    echo 'macOS metadata files found:'
    printf '  %s\n' "${files[@]}"
  fi

  case "$CLEAN_METADATA" in
    yes) ;;
    no) die 'macOS metadata files found; use --clean-metadata to remove them' ;;
    ask)
      while true; do
        printf 'Delete these files now? [y/N] '
        if ! IFS= read -r answer; then
          die 'no answer received; use --clean-metadata or --no-clean-metadata for unattended builds'
        fi
        case "$answer" in
          y|Y|yes|YES|Yes) break ;;
          ''|n|N|no|NO|No) die 'metadata cleanup declined; build aborted' ;;
          *) echo 'Please answer yes or no.' ;;
        esac
      done
      ;;
    *) die "invalid metadata option: $CLEAN_METADATA" ;;
  esac

  for file in "${files[@]}"; do
    rm -f "$file" || die "cannot remove metadata file: $file"
    echo "Removed metadata file: $file"
  done
}

# Function: load_sources
# Read and validate the external, pipe separated package source table.
load_sources () {
  local line id name url digest ver lic extra previous previous_id previous_name

  [ -f "$SOURCES_FILE" ] || die "missing source table: $SOURCES_FILE"

  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in
      ''|\#*) continue ;;
    esac

    IFS='|' read -r id name url digest ver lic extra <<< "$line"
    [[ "$id" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "invalid component ID: $id"
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$ ]] || die "invalid archive name: $name"
    [[ "$url" == https://* ]] || die "HTTPS URL required for $id"
    [[ "$digest" =~ ^[0-9a-f]{64}$ || "$digest" =~ ^sha1:[0-9a-f]{40}$ ]] || die "invalid checksum for $id"
    [[ -n "$ver" && -n "$lic" && -z "$extra" ]] || die "invalid source row: $id"

    # Bash 3.2 on macOS does not support associative arrays.
    for previous in ${PINS[@]+"${PINS[@]}"}; do
      IFS='|' read -r previous_id previous_name _ <<< "$previous"
      [ "$id" != "$previous_id" ] || die "duplicate component: $id"
      [ "$name" != "$previous_name" ] || die "duplicate archive: $name"
    done
    PINS+=("$line")
  done < "$SOURCES_FILE"

  archive_name bootsector >/dev/null || die "missing source component: bootsector"
}

# Function: archive_name
# Resolve a stable component ID to its configured cache filename.
# Parameters:
# - $1: Component ID
archive_name () {
  local row id name

  for row in ${PINS[@]+"${PINS[@]}"}; do
    IFS='|' read -r id name _ <<< "$row"
    if [ "$id" = "$1" ]; then
      printf '%s\n' "$name"
      return 0
    fi
  done

  return 1
}

# Function: choose_refresh
# Ask once whether to refresh an existing archive cache, unless overridden.
choose_refresh () {
  local file answer cached=no

  [ "$REFRESH" = ask ] || return 0

  for file in "$CACHE_DIR"/*.zip; do
    if [ -f "$file" ]; then
      cached=yes
      break
    fi
  done

  if [ "$cached" = no ]; then
    REFRESH=no
    return 0
  fi

  while true; do
    printf 'Refresh cached source archives? [y/N] '
    if ! IFS= read -r answer; then
      die 'no answer received; use --refresh or --no-refresh for unattended builds'
    fi
    case "$answer" in
      y|Y|yes|YES|Yes) REFRESH=yes; return 0 ;;
      ''|n|N|no|NO|No) REFRESH=no; return 0 ;;
      *) echo 'Please answer yes or no.' ;;
    esac
  done
}

# Function: checksum
# Calculate a SHA1 or SHA256 digest on Linux or macOS.
# Parameters:
# - $1: SHA algorithm (1 or 256)
# - $2: File path
checksum () {
  local algorithm="$1" filename="$2"
  
  shasum -a "$algorithm" "$filename" | awk '{print $1}'
}

# Function: check_digest
# Verify an archive against its configured checksum.
# Parameters:
# - $1: File path
# - $2: Expected digest (SHA256 or sha1:...)
check_digest () {
  local algorithm=256 expected="$2"

  if [[ "$expected" == sha1:* ]]; then
    algorithm=1
    expected="${expected#sha1:}"
  fi
  shasum -a "$algorithm" -c -s <<< "$expected  $1"
}

# Function: fetch
# Reuse a valid archive or download, verify and cache a replacement.
# Parameters:
# - $1: Cache filename
# - $2: Source URL
# - $3: Expected checksum
fetch () (
  local name="$1" url="$2" digest="$3"
  local dst="$CACHE_DIR/$name" tmp

  if [ "$REFRESH" = no ] && [ -f "$dst" ]; then
    if check_digest "$dst" "$digest"; then
      echo "cache : $name (checksum OK)"
      return 0
    fi
    echo "cache : $name invalid or outdated; downloading again"
  fi

  # Download outside the synced project directory.
  tmp="$(mktemp "${TMPDIR:-/tmp}/download.XXXXXXXX")"
  trap 'rm -f "$tmp"' EXIT

  echo "fetch : $url"
  curl -fsSL --retry 2 -o "$tmp" "$url" || die "download failed: $url"

  cp "$tmp" "$STAGE_DIR/$name"
  check_digest "$STAGE_DIR/$name" "$digest" || die "checksum mismatch: $name"
  mv -f "$STAGE_DIR/$name" "$dst"

  echo "fetch : $name (checksum OK)"
)

# Function: fetch_sources
# Fetch all configured upstream packages.
fetch_sources () {
  local row id name url digest ver lic

  choose_refresh

  for row in "${PINS[@]}"; do
    IFS='|' read -r id name url digest ver lic <<< "$row"
    fetch "$name" "$url" "$digest"
  done
}

# Function: load_files
# Read the distribution file table and validate its upstream component IDs.
# Parameters:
# - $@: Valid build targets
load_files () {
  local line file component member targets upx extra target allowed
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
      for allowed in "$@"; do
        [ "$target" != "$allowed" ] || continue 2
      done
      die "invalid build target: $target ($file)"
    done

    if [ "$component" != dist ]; then
      archive_name "$component" >/dev/null || die "missing source component: $component"
    fi
    FILE_ROWS+=("$line")
  done < "$FILES_FILE"

  [ "${#FILE_ROWS[@]}" -gt 0 ] || die "empty file table: $FILES_FILE"
}

# Function: extract
# Extract a ZIP member by exact archive path or case insensitive basename,
# preferring a unique BIN entry when multiple basenames match.
# Parameters:
# - $1: Component ID
# - $2: Filename or exact archive path
# - $3: Destination path
extract () {
  local component="$1" name="$2" out="$3"
  local archive zip list

  archive="$(archive_name "$component")" || die "unknown component: $component"
  zip="$CACHE_DIR/$archive"

  list="$name"
  if [[ "$name" != */* ]]; then
    list="$(unzip -Z1 "$zip" | awk -F/ -v n="$name" 'toupper($NF)==toupper(n) {print}')"
    if [[ "$list" == *$'\n'* ]]; then
      list="$(printf '%s\n' "$list" | awk 'toupper($0) ~ /(^|\/)BIN\//')"
      [ -n "$list" ] || die "ambiguous $name in $archive"
    fi
    [ -n "$list" ] || die "$name missing in $archive"
    [[ "$list" != *$'\n'* ]] || die "ambiguous $name in $archive"
  fi

  unzip -p "$zip" "$list" > "$out" || die "cannot extract $list"
  [ -s "$out" ] || die "empty file: $list"
}

# Function: copy_distfile
# Copy a local distribution file, preferring the build specific variant.
# Parameters:
# - $1: Relative source path in DISTFILES
# - $2: Destination path
# - $3: Floppy format in KiB or PORTABLE
copy_distfile () {
  local file="$1" out="$2" format="$3"
  local source="$DISTFILES_DIR/$file"
  local variant="$DISTFILES_DIR/${file%.*}.${format}.${file##*.}"

  if [ -f "$variant" ]; then
    source="$variant"
  fi
  cp "$source" "$out"
}

# Function: targets_match
# Return 0 if a comma separated target list contains any requested target.
# Parameters:
# - $1: Target list from files.conf
# - $2 onwards: Requested targets
targets_match () {
  local targets="$1" target
  shift
  for target in "$@"; do
    [[ ",$targets," == *",$target,"* ]] && return 0
  done
  return 1
}

# Function: prepare_payload
# Stage selected files in files.conf order, once per selected row.
# Parameters:
# - $1: Payload directory (new or empty)
# - $2: Floppy format in KiB or PORTABLE (flat layout)
# - $3 onwards: Target groups to include (any match, at least one group)
# Requested groups without matching entries are ignored.
# Inputs: FILE_ROWS from load_files, UPX_MODE (YES, NO or SELECT),
# UPX_SELECTION (formats for SELECT), existing extraction environment.
# Outputs: PAYLOAD_FILES (staged destination names), PAYLOAD_TARGETS (their
# corresponding comma separated target lists). Both arrays are reset.
# Does not allocate disks, change file order or validate boot file placement.
# Stop the build on errors, including duplicate destinations or no files selected.
prepare_payload () {
  local payload="$1" format="$2"
  local row file component member targets upx dest out use_upx=no
  shift 2

  case "$UPX_MODE" in
    YES) use_upx=yes ;;
    NO) ;;
    SELECT)
      if targets_match "$format" ${UPX_SELECTION[@]+"${UPX_SELECTION[@]}"}; then
        use_upx=yes
      fi
      ;;
    *) die "invalid UPX mode: $UPX_MODE" ;;
  esac

  PAYLOAD_FILES=()
  PAYLOAD_TARGETS=()
  mkdir -p "$payload"

  for row in "${FILE_ROWS[@]}"; do
    IFS='|' read -r file component member targets upx <<< "$row"
    targets_match "$targets" "$@" || continue

    dest="$file"
    if [ "$format" = PORTABLE ]; then
      dest="${file##*/}"
    fi
    out="$payload/$dest"
    [ ! -e "$out" ] || die "duplicate destination: $dest ($format)"
    mkdir -p "${out%/*}"

    if [ "$component" = dist ]; then
      copy_distfile "$file" "$out" "$format"
    else
      extract "$component" "${member:-${file##*/}}" "$out"
    fi

    if [ "$upx" = yes ] && [ "$use_upx" = yes ]; then
      compress_payload "$payload" "$dest"
    fi

    PAYLOAD_FILES+=("$dest")
    PAYLOAD_TARGETS+=("$targets")
  done

  [ "${#PAYLOAD_FILES[@]}" -gt 0 ] || die "no files selected for $format"
}

# Function: select_payload_files
# Filter the most recently prepared payload by target group, preserving order.
# Parameters:
# - $@: Target groups to include (any match)
# Output: SELECTED_FILES array (reset; may be empty).
# Call before modifying PAYLOAD_FILES. Does not change the staged files or
# the PAYLOAD_FILES and PAYLOAD_TARGETS arrays.
select_payload_files () {
  local i
  SELECTED_FILES=()
  for i in "${!PAYLOAD_FILES[@]}"; do
    if targets_match "${PAYLOAD_TARGETS[i]}" "$@"; then
      SELECTED_FILES+=("${PAYLOAD_FILES[i]}")
    fi
  done
}

# Function: bytes
# Determine the exact length of a file.
# Parameters:
# - $1: File path
bytes () {
  wc -c < "$1" | tr -d ' '
}

# Function: free_bytes
# Obtain the actual free space of a formatted floppy image using mtools.
# Parameters:
# - $1: Image path
free_bytes () {
  local actual

  actual="$(mdir -i "$1" :: | awk '/bytes free/ {gsub(/[^0-9]/,"",$0); print $0}')" || return 1
  case "$actual" in
    ''|*[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$actual"
}

# Function: prepare_boot_sector
# Extract the FreeDOS FAT12 boot sector from the pinned donor floppy image.
prepare_boot_sector () {
  extract bootsector 720k/x86BOOT.img "$STAGE_DIR/x86BOOT.img"
  dd if="$STAGE_DIR/x86BOOT.img" bs=512 count=1 of="$STAGE_DIR/boot.bin" 2>/dev/null
  [ "$(bytes "$STAGE_DIR/boot.bin")" = 512 ] || die 'invalid boot sector'
}

# Function: prepare_archive_manifest
# Calculate upstream archive information once for all image manifests.
prepare_archive_manifest () {
  local row id name url digest ver lic verification actual

  # I keep my local repos on OneDrive, which is sync'ed across multiple machines.
  # However, that causes sometimes issue du to delays when synchronization occurs.
  # Adding this little sleep here helps to avoid race conditions with OneDrive synchronization.
  # It's totally not needed when you don't use OneDrive for your local repositories.
  sleep 1

  {
    printf 'Upstream archives:\n\n' || return 1
    for row in "${PINS[@]}"; do
      IFS='|' read -r id name url digest ver lic <<< "$row"
      case "$digest" in
        sha1:*) verification="sha1 ${digest#sha1:}" ;;
        *) verification="sha256 $digest" ;;
      esac
      actual="$(checksum 256 "$CACHE_DIR/$name")" || die "cannot checksum archive: $name"
      printf '%s\n  url: %s\n  sha256: %s\n  verification: %s\n  license: %s\n' \
        "$ver" "$url" "$actual" "$verification" "$lic" || return 1
    done
  } > "$ARCHIVE_MANIFEST_FILE"
}

# Function: report_payload
# Display the size of each file in a payload.
# Parameters:
# - $1: Payload directory
# - $2 onwards: Payload filenames
report_payload () {
  local payload="$1" file n
  shift

  for file in "$@"; do
    n="$(bytes "$payload/$file")" || die "cannot read file size: $file"
    printf '%-14s %9d\n' "$file" "$n" || return 1
  done | sort
}

# Function: exit_function
# Remove the temporary build directory on exit.
exit_function () {
  rm -rf "$STAGE_DIR"
}

# Function: write_manifest
# Write the complete image or portable distribution manifest.
# Parameters:
# - $1: Payload directory
# - $2: Image or ZIP archive path
# - $3: Size in KiB or PORTABLE
# - $4: Bootable (yes/no)
# - $5: Actual free bytes (empty for PORTABLE)
# - $6 onwards: Payload filenames
write_manifest () {
  local payload="$1" artifact="$2" size="$3" boot="$4" actual="$5"
  local file kind=image archive_bytes built_utc artifact_digest n digest
  local manifest="${artifact%.*}.manifest.txt" format payload_title
  shift 5

  if [ "$size" = PORTABLE ]; then
    kind=archive
    archive_bytes="$(bytes "$artifact")" || die "cannot read archive size: $artifact"
    format="${artifact##*/} ($archive_bytes bytes)"
    payload_title="Portable payload (bytes):"
  else
    format="${artifact##*/} ($size KiB)"
    payload_title="$size KiB payload (bytes):"
  fi
  built_utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || die "cannot determine build date"
  artifact_digest="$(checksum 256 "$artifact")" || die "cannot checksum artifact: $artifact"

  {
    echo "project: $PROJECT_NAME" || return 1
    echo "builder_version: $VERSION" || return 1
    echo "$kind: ${artifact##*/}" || return 1
    if [ "$kind" = image ]; then
      echo "geometry_kib: $size" || return 1
      echo "bootable_by_design: $boot" || return 1
      echo "free_bytes: $actual" || return 1
    else
      echo "archive_bytes: $archive_bytes" || return 1
      echo "bootable_by_design: $boot" || return 1
    fi
    echo "built_utc: $built_utc" || return 1
    echo "${kind}_sha256: $artifact_digest" || return 1
  } > "$manifest" || return 1

  {
    printf '\n\nformat: %s\n\n' "$format" || return 1
    # Keep internal listing spacing, but remove leading and trailing blank lines.
    {
      if [ "$kind" = image ]; then
        mdir -i "$artifact" :: || die "cannot list image: $artifact"
      else
        (cd "${artifact%/*}" && unzip -l "${artifact##*/}") || die "cannot list archive: $artifact"
      fi
    } | awk 'NF { while (blank > 0) { print ""; blank-- } print; seen=1; next } seen { blank++ }' || return 1
    printf '\n\n%s\n\n' "$payload_title" || return 1
    report_payload "$payload" "$@" || die "cannot write payload report: $artifact"
  } | tee -a "$manifest" || return 1

  {
    printf '\n\nFiles (bytes, SHA256):\n\n' || return 1
    for file in "$@"; do
      n="$(bytes "$payload/$file")" || die "cannot read file size: $file"
      digest="$(checksum 256 "$payload/$file")" || die "cannot checksum file: $file"
      printf '%s %s %s\n' "$file" "$n" "$digest" || return 1
    done
    printf '\n\n' || return 1
    cat "$ARCHIVE_MANIFEST_FILE" || die "cannot read archive manifest: $ARCHIVE_MANIFEST_FILE"
  } >> "$manifest"
}

# Function: validate_boot_payload
# Check the ordered list intended for a bootable floppy.
# KERNEL.SYS must be first and COMMAND.COM must be present.
# Parameters:
# - $@: Payload filenames in copy order
validate_boot_payload () {
  local file

  [ "${1:-}" = KERNEL.SYS ] || die "KERNEL.SYS must be first"
  for file in "$@"; do
    [ "$file" != COMMAND.COM ] || return 0
  done
  die "COMMAND.COM must be a boot file"
}

# Function: make_image
# Create and format an empty floppy image, then verify its size.
# Parameters:
# - $1: Image path
# - $2: Size in KiB
# - $3: Volume label
# - $4: Bootable (yes/no)
make_image () {
  local img="$1" size="$2" label="$3" boot="$4"

  mkdir -p "${img%/*}" || die "cannot create output directory: ${img%/*}"
  rm -f "$img" || die "cannot remove staged image: $img"

  if [ "$boot" = yes ]; then
    mformat -i "$img" -C -f "$size" -B "$STAGE_DIR/boot.bin" -v "$label" :: || die "cannot format $img"
  else
    mformat -i "$img" -C -f "$size" -v "$label" :: || die "cannot format $img"
  fi

  [ "$(bytes "$img")" = "$((size * 1024))" ] || die "wrong image size: ${img##*/}"
}

# Function: copy_payload
# Copy the staged payload and check the actual free space.
# Return 1 if the payload cannot fit while retaining the runtime reserve.
# Other failures stop the build.
# Parameters:
# - $1: Payload directory
# - $2: Image path
# - $3 onwards: Payload filenames
copy_payload () {
  local payload="$1" img="$2"
  local file sub_dir actual n
  shift 2

  # Create only directories required by the selected files.
  find "$payload" -mindepth 1 -type d | sort | while IFS= read -r sub_dir; do
    sub_dir="${sub_dir#"$payload/"}"
    for file in "$@"; do
      if [[ "$file" == "$sub_dir/"* ]]; then
        mmd -i "$img" "::$sub_dir" || die "cannot create directory $sub_dir in $img"
        break
      fi
    done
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

  if [ "$actual" -lt "$RESERVE" ]; then
    echo "Runtime reserve not met: ${img##*/}"
    return 1
  fi
}

# Function: convert_image
# Create the requested additional formats from the completed raw floppy image.
# Parameters:
# - $1: Image path
# - $2: Size in KiB
convert_image () {
  local img="$1" size="$2"
  local base="${img%.*}"

  if [ "$BUILD_HFE" = yes ]; then
    gw convert --format "ibm.$size" "$img" "$base.hfe" || die "cannot create HFE image: $img"
    [ -s "$base.hfe" ] || die "missing HFE image: $base.hfe"
  fi

  if [ "$BUILD_KRYOFLUX" = yes ]; then
    mkdir -p "$base.kryoflux" || die "cannot create KryoFlux directory: $base.kryoflux"
    gw convert --format "ibm.$size" "$img" "$base.kryoflux/track00.0.raw" || die "cannot create KryoFlux streams: $img"
    [ -s "$base.kryoflux/track00.0.raw" ] || die "missing KryoFlux streams: $base.kryoflux"
  fi
}

# Function: finish_image
# Write the manifest and report, then create the requested additional formats.
finish_image () {
  local payload="$1" img="$2" size="$3" boot="$4" actual
  shift 4

  actual="$(free_bytes "$img")" || die "cannot determine free space: ${img##*/}"
  write_manifest "$payload" "$img" "$size" "$boot" "$actual" "$@" || die "cannot write manifest: $img"

  convert_image "$img" "$size"
}

# Function: compress_payload
# Compress the selected executables using 8086 compatible UPX compression.
# Parameters:
# - $1: Payload directory
# - $2 onwards: Payload filenames
compress_payload () {
  local payload="$1" file unpack_dir
  local unpacked
  shift

  for file in "$@"; do
    if deark -l "$payload/$file" 2>&1 |
      grep -F 'compressed with PKLITE' >/dev/null; then

      echo "Decompress PKLITE: $file"

      unpack_dir="$(mktemp -d "$STAGE_DIR/pklite.XXXXXX")" || die "cannot create PKLITE output directory"
      deark -m pklite -od "$unpack_dir" "$payload/$file" || die "cannot decompress PKLITE: $file"
      unpacked=("$unpack_dir"/*)
      [ "${#unpacked[@]}" -eq 1 ] && [ -f "${unpacked[0]}" ] && [ -s "${unpacked[0]}" ] || die "unexpected PKLITE output: $file"
      mv -f "${unpacked[0]}" "$payload/$file" || die "cannot replace PKLITE file: $file"
      rmdir "$unpack_dir"
    fi

    "$UPX" --8086 --best "$payload/$file" || die "cannot compress with UPX: $file"
    "$UPX" -t "$payload/$file" || die "UPX integrity test failed: $file"
  done
}

# Function: publish_images
# Publish complete staged floppy image sets, replacing obsolete images.
publish_images () {
  local old="$STAGE_DIR/previous-images"
  if [ -e "$IMAGE_DIR" ]; then
    mv "$IMAGE_DIR" "$old" || die 'cannot stage previous image output'
  fi
  if ! mv "$OUTPUT_DIR" "$IMAGE_DIR"; then
    if [ -e "$old" ]; then
      mv "$old" "$IMAGE_DIR" || {
        # Preserve the previous output even if recovery fails.
        trap - EXIT
        die "cannot restore previous images; saved at $old"
      }
    fi
    die 'cannot publish image output'
  fi
}
