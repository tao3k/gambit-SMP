// -*- mode: quint -*-
// Model 73: Unified Package Bundle Link CAS (`libgerbil-bundle.o1`)
//
// Models content-addressed caching of `build-directory-bundle!` (`link-package-bundle`)
// sharing the caller's single `:std/make/cas` `CasStore` & `CasLease` (`Rule 4d`):
//   1. inv_BundleKeyCompleteSoundness:
//        Key binds ABI/toolchain, `libdir` pkg-tag, deduplicated linker flags +
//        static archive digests, ordered module rows (including pure manifest
//        loaders), every compiled `.o` SHA-256, and every compiled `.c`
//        `#ifdef ___LINKER_INFO` digest; any mutation misses stale CAS entries.
//   2. inv_BundleHitZeroNativeLinkAndSingleLease:
//        Warm CAS hit executes 0 native `gsc -link` / `cc` / `ld` steps while
//        sharing the single `CasStore` & `CasLease`.
//   3. inv_BundleAtomicFreshInodeWritableAndCausalMtime:
//        Materialization stages to temp + atomic rename to a fresh inode (never
//        overwriting a `dlopen`-mapped Mach-O inode in place), sets writable
//        `0644` COW clone (never hardlinks a CAS blob), and stamps causal
//        `mtime >= max_input_mtime` so runtime loader freshness checks accept it.
//   4. inv_BundleForceBypass:
//        `force: #t` bypasses CAS lookup and runs native link.
//   5. inv_BundleNoMidLinkInputRaceCommit:
//        If any `.o`/`.c`/`.a` input mutates mid-link (`input_mtime > snap_in_mtime`),
//        the raced bundle is never committed into CAS.
//   6. inv_BundleNoDanglingManifest:
//        Every published manifest references an existing blob (`blob_present`).
//   7. inv_BundleLinkerInfoRequired:
//        Missing/malformed `#ifdef ___LINKER_INFO` (`0`) fails closed and bypasses CAS.

module unified_bundle_link_cas {
  const MAX_TIME: int
  const FAULT_MODE: int
  // FAULT_MODE:
  //   0 = positive model (bug-free)
  //   1 = M1_OmitLinkerInfoFromKey
  //   2 = M2_OmitLdFlagsOrStaticArchiveFromKey
  //   3 = M3_OmitLibdirTagFromKey
  //   4 = M4_SkipForceBypass
  //   5 = M5_CommitMidLinkInputRace
  //   6 = M6_OverwriteInPlaceMappedInode
  //   7 = M7_PreserveOldMtimeOnMaterialize
  //   8 = M8_PublishManifestWithoutBlob

  pure val MODS: Set[int] = Set(0, 1)
  pure val MAX_VER: int = 2

  type ManifestEntry = {
    bundle_hash: int,
    blob_present: bool,
    stored_mtime: int
  }

  var abi_ver: int
  var libdir_tag: int
  var ld_flags_ver: int
  var obj_ver: int -> int         // mod -> 1..2
  var link_info_ver: int -> int   // mod -> 0..2 (0 = malformed/missing)
  var input_mtime: int
  var clock: int

  var cas_store_count: int
  var active_leases: int
  var cas_manifests: int -> ManifestEntry

  var disk_present: bool
  var disk_hash: int
  var disk_inode: int
  var disk_writable: bool
  var disk_hardlinked_cas: bool
  var disk_mtime: int
  var mapped_inode: int
  var mutated_mapped_inode: bool
  var next_inode: int

  var phase: str                  // "Idle" | "Linking" | "Done"
  var force_mode: bool
  var snap_key: int
  var snap_valid: bool
  var snap_hash: int
  var snap_in_mtime: int
  var snap_raced: bool
  var last_was_hit: bool
  var last_native_links: int

  pure def trueBundleHash(abi: int, ltag: int, ldf: int, o0: int, o1: int, li0: int, li1: int): int =
    abi * 1000000 + ltag * 100000 + ldf * 10000 + o0 * 1000 + o1 * 100 + li0 * 10 + li1

  pure def computeKey(abi: int, ltag: int, ldf: int, o0: int, o1: int, li0: int, li1: int): int = {
    val k_ltag = if (FAULT_MODE == 3) 1 else ltag
    val k_ldf  = if (FAULT_MODE == 2) 1 else ldf
    val k_li0  = if (FAULT_MODE == 1) 1 else li0
    val k_li1  = if (FAULT_MODE == 1) 1 else li1
    trueBundleHash(abi, k_ltag, k_ldf, o0, o1, k_li0, k_li1)
  }

  def curTrueHash: int =
    trueBundleHash(abi_ver, libdir_tag, ld_flags_ver,
                   obj_ver.get(0), obj_ver.get(1),
                   link_info_ver.get(0), link_info_ver.get(1))

  def curKey: int =
    computeKey(abi_ver, libdir_tag, ld_flags_ver,
               obj_ver.get(0), obj_ver.get(1),
               link_info_ver.get(0), link_info_ver.get(1))

  def curKeyValid: bool =
    link_info_ver.get(0) > 0 and link_info_ver.get(1) > 0

  action init = all {
    abi_ver' = 1,
    libdir_tag' = 1,
    ld_flags_ver' = 1,
    obj_ver' = Map(0 -> 1, 1 -> 1),
    link_info_ver' = Map(0 -> 1, 1 -> 1),
    input_mtime' = 1,
    clock' = 1,
    cas_store_count' = 1,
    active_leases' = 1,
    cas_manifests' = Map(),
    disk_present' = false,
    disk_hash' = 0,
    disk_inode' = 0,
    disk_writable' = false,
    disk_hardlinked_cas' = false,
    disk_mtime' = 0,
    mapped_inode' = 0,
    mutated_mapped_inode' = false,
    next_inode' = 1,
    phase' = "Idle",
    force_mode' = false,
    snap_key' = computeKey(1, 1, 1, 1, 1, 1, 1),
    snap_valid' = true,
    snap_hash' = 0,
    snap_in_mtime' = 0,
    snap_raced' = false,
    last_was_hit' = false,
    last_native_links' = 0,
  }

  action startBundleBuild(force: bool): bool = {
    val t_next = clock + 1
    val k = curKey
    val valid = curKeyValid
    val can_probe = valid and (not(force) or FAULT_MODE == 4)
    val hit = can_probe and cas_manifests.keys().contains(k) and cas_manifests.get(k).blob_present
    all {
      phase != "Linking",
      clock < MAX_TIME,
      if (hit) {
        val entry = cas_manifests.get(k)
        val overwrite = FAULT_MODE == 6 and disk_present
        val new_inode = if (overwrite) disk_inode else next_inode
        val clobbered = overwrite and mapped_inode == disk_inode and mapped_inode != 0
        val new_mtime = if (FAULT_MODE == 7) entry.stored_mtime else t_next
        all {
          clock' = t_next,
          phase' = "Done",
          force_mode' = force,
          snap_key' = k,
          snap_valid' = valid,
          snap_hash' = entry.bundle_hash,
          snap_in_mtime' = input_mtime,
          snap_raced' = false,
          last_was_hit' = true,
          last_native_links' = 0,
          disk_present' = true,
          disk_hash' = entry.bundle_hash,
          disk_inode' = new_inode,
          disk_writable' = true,
          disk_hardlinked_cas' = false,
          disk_mtime' = new_mtime,
          mutated_mapped_inode' = (mutated_mapped_inode or clobbered),
          next_inode' = if (overwrite) next_inode else next_inode + 1,
          abi_ver' = abi_ver, libdir_tag' = libdir_tag, ld_flags_ver' = ld_flags_ver,
          obj_ver' = obj_ver, link_info_ver' = link_info_ver, input_mtime' = input_mtime,
          cas_store_count' = cas_store_count, active_leases' = active_leases,
          cas_manifests' = cas_manifests, mapped_inode' = mapped_inode,
        }
      } else all {
        clock' = t_next,
        phase' = "Linking",
        force_mode' = force,
        snap_key' = k,
        snap_valid' = valid,
        snap_hash' = curTrueHash,
        snap_in_mtime' = input_mtime,
        snap_raced' = false,
        last_was_hit' = false,
        last_native_links' = 1,
        abi_ver' = abi_ver, libdir_tag' = libdir_tag, ld_flags_ver' = ld_flags_ver,
        obj_ver' = obj_ver, link_info_ver' = link_info_ver, input_mtime' = input_mtime,
        cas_store_count' = cas_store_count, active_leases' = active_leases,
        cas_manifests' = cas_manifests, disk_present' = disk_present, disk_hash' = disk_hash,
        disk_inode' = disk_inode, disk_writable' = disk_writable,
        disk_hardlinked_cas' = disk_hardlinked_cas, disk_mtime' = disk_mtime,
        mapped_inode' = mapped_inode, mutated_mapped_inode' = mutated_mapped_inode,
        next_inode' = next_inode,
      }
    }
  }

  action finishNativeLink: bool = {
    val t_out = clock + 1
    val raced = snap_raced or input_mtime > snap_in_mtime
    val produced_hash = if (raced) curTrueHash else snap_hash
    val should_commit = snap_valid and (not(raced) or FAULT_MODE == 5)
    val blob_ok = FAULT_MODE != 8
    val next_cas =
      if (should_commit)
        cas_manifests.put(snap_key, { bundle_hash: produced_hash, blob_present: blob_ok, stored_mtime: t_out })
      else
        cas_manifests
    val overwrite = FAULT_MODE == 6 and disk_present
    val new_inode = if (overwrite) disk_inode else next_inode
    val clobbered = overwrite and mapped_inode == disk_inode and mapped_inode != 0
    all {
      phase == "Linking",
      clock < MAX_TIME,
      clock' = t_out,
      phase' = "Done",
      cas_manifests' = next_cas,
      disk_present' = true,
      disk_hash' = produced_hash,
      disk_inode' = new_inode,
      disk_writable' = true,
      disk_hardlinked_cas' = false,
      disk_mtime' = t_out,
      mutated_mapped_inode' = (mutated_mapped_inode or clobbered),
      next_inode' = if (overwrite) next_inode else next_inode + 1,
      abi_ver' = abi_ver, libdir_tag' = libdir_tag, ld_flags_ver' = ld_flags_ver,
      obj_ver' = obj_ver, link_info_ver' = link_info_ver, input_mtime' = input_mtime,
      cas_store_count' = cas_store_count, active_leases' = active_leases,
      mapped_inode' = mapped_inode, force_mode' = force_mode, snap_key' = snap_key,
      snap_valid' = snap_valid, snap_hash' = snap_hash, snap_in_mtime' = snap_in_mtime,
      snap_raced' = snap_raced, last_was_hit' = last_was_hit, last_native_links' = last_native_links,
    }
  }

  // Clean `libdir` (`rm -rf lib`) and re-materialize identical upstream Stage-0/1/2
  // inputs at a newer filesystem mtime (`t_next > stored_mtime`) while preserving CAS.
  action cleanLibdir: bool = {
    val t_next = clock + 1
    all {
      phase != "Linking",
      disk_present,
      clock < MAX_TIME,
      clock' = t_next,
      input_mtime' = t_next,
      disk_present' = false,
      disk_hash' = 0,
      disk_inode' = 0,
      disk_writable' = false,
      disk_hardlinked_cas' = false,
      disk_mtime' = 0,
      phase' = "Idle",
      abi_ver' = abi_ver, libdir_tag' = libdir_tag, ld_flags_ver' = ld_flags_ver,
      obj_ver' = obj_ver, link_info_ver' = link_info_ver,
      cas_store_count' = cas_store_count, active_leases' = active_leases,
      cas_manifests' = cas_manifests, mapped_inode' = mapped_inode,
      mutated_mapped_inode' = mutated_mapped_inode, next_inode' = next_inode,
      force_mode' = force_mode, snap_key' = snap_key, snap_valid' = snap_valid,
      snap_hash' = snap_hash, snap_in_mtime' = snap_in_mtime, snap_raced' = snap_raced,
      last_was_hit' = last_was_hit, last_native_links' = last_native_links,
    }
  }

  action dlopenCurrentBundle: bool = all {
    disk_present,
    mapped_inode == 0,
    mapped_inode' = disk_inode,
    abi_ver' = abi_ver, libdir_tag' = libdir_tag, ld_flags_ver' = ld_flags_ver,
    obj_ver' = obj_ver, link_info_ver' = link_info_ver, input_mtime' = input_mtime,
    clock' = clock, cas_store_count' = cas_store_count, active_leases' = active_leases,
    cas_manifests' = cas_manifests, disk_present' = disk_present, disk_hash' = disk_hash,
    disk_inode' = disk_inode, disk_writable' = disk_writable,
    disk_hardlinked_cas' = disk_hardlinked_cas, disk_mtime' = disk_mtime,
    mutated_mapped_inode' = mutated_mapped_inode, next_inode' = next_inode,
    phase' = phase, force_mode' = force_mode, snap_key' = snap_key, snap_valid' = snap_valid,
    snap_hash' = snap_hash, snap_in_mtime' = snap_in_mtime, snap_raced' = snap_raced,
    last_was_hit' = last_was_hit, last_native_links' = last_native_links,
  }

  action mutateObj(m: int): bool = {
    val t_next = clock + 1
    all {
      clock < MAX_TIME,
      obj_ver.get(m) < MAX_VER,
      clock' = t_next,
      input_mtime' = t_next,
      obj_ver' = obj_ver.set(m, obj_ver.get(m) + 1),
      snap_raced' = (snap_raced or (phase == "Linking")),
      phase' = if (phase == "Done") "Idle" else phase,
      abi_ver' = abi_ver, libdir_tag' = libdir_tag, ld_flags_ver' = ld_flags_ver,
      link_info_ver' = link_info_ver, cas_store_count' = cas_store_count,
      active_leases' = active_leases, cas_manifests' = cas_manifests,
      disk_present' = disk_present, disk_hash' = disk_hash, disk_inode' = disk_inode,
      disk_writable' = disk_writable, disk_hardlinked_cas' = disk_hardlinked_cas,
      disk_mtime' = disk_mtime, mapped_inode' = mapped_inode,
      mutated_mapped_inode' = mutated_mapped_inode, next_inode' = next_inode,
      force_mode' = force_mode, snap_key' = snap_key, snap_valid' = snap_valid,
      snap_hash' = snap_hash, snap_in_mtime' = snap_in_mtime,
      last_was_hit' = last_was_hit, last_native_links' = last_native_links,
    }
  }

  action mutateLinkerInfo(m: int, v: int): bool = {
    val t_next = clock + 1
    all {
      clock < MAX_TIME,
      v != link_info_ver.get(m),
      clock' = t_next,
      input_mtime' = t_next,
      link_info_ver' = link_info_ver.set(m, v),
      snap_raced' = (snap_raced or (phase == "Linking")),
      phase' = if (phase == "Done") "Idle" else phase,
      abi_ver' = abi_ver, libdir_tag' = libdir_tag, ld_flags_ver' = ld_flags_ver,
      obj_ver' = obj_ver, cas_store_count' = cas_store_count,
      active_leases' = active_leases, cas_manifests' = cas_manifests,
      disk_present' = disk_present, disk_hash' = disk_hash, disk_inode' = disk_inode,
      disk_writable' = disk_writable, disk_hardlinked_cas' = disk_hardlinked_cas,
      disk_mtime' = disk_mtime, mapped_inode' = mapped_inode,
      mutated_mapped_inode' = mutated_mapped_inode, next_inode' = next_inode,
      force_mode' = force_mode, snap_key' = snap_key, snap_valid' = snap_valid,
      snap_hash' = snap_hash, snap_in_mtime' = snap_in_mtime,
      last_was_hit' = last_was_hit, last_native_links' = last_native_links,
    }
  }

  action mutateLdFlags: bool = {
    val t_next = clock + 1
    all {
      clock < MAX_TIME,
      ld_flags_ver < MAX_VER,
      clock' = t_next,
      input_mtime' = t_next,
      ld_flags_ver' = ld_flags_ver + 1,
      snap_raced' = (snap_raced or (phase == "Linking")),
      phase' = if (phase == "Done") "Idle" else phase,
      abi_ver' = abi_ver, libdir_tag' = libdir_tag, obj_ver' = obj_ver,
      link_info_ver' = link_info_ver, cas_store_count' = cas_store_count,
      active_leases' = active_leases, cas_manifests' = cas_manifests,
      disk_present' = disk_present, disk_hash' = disk_hash, disk_inode' = disk_inode,
      disk_writable' = disk_writable, disk_hardlinked_cas' = disk_hardlinked_cas,
      disk_mtime' = disk_mtime, mapped_inode' = mapped_inode,
      mutated_mapped_inode' = mutated_mapped_inode, next_inode' = next_inode,
      force_mode' = force_mode, snap_key' = snap_key, snap_valid' = snap_valid,
      snap_hash' = snap_hash, snap_in_mtime' = snap_in_mtime,
      last_was_hit' = last_was_hit, last_native_links' = last_native_links,
    }
  }

  action switchLibdirTag: bool = {
    val t_next = clock + 1
    all {
      phase != "Linking",
      clock < MAX_TIME,
      libdir_tag < MAX_VER,
      clock' = t_next,
      input_mtime' = t_next,
      libdir_tag' = libdir_tag + 1,
      disk_present' = false,
      disk_hash' = 0,
      disk_inode' = 0,
      disk_mtime' = 0,
      disk_writable' = false,
      disk_hardlinked_cas' = false,
      phase' = "Idle",
      snap_raced' = false,
      abi_ver' = abi_ver, ld_flags_ver' = ld_flags_ver, obj_ver' = obj_ver,
      link_info_ver' = link_info_ver, cas_store_count' = cas_store_count,
      active_leases' = active_leases, cas_manifests' = cas_manifests,
      mapped_inode' = mapped_inode, mutated_mapped_inode' = mutated_mapped_inode,
      next_inode' = next_inode, force_mode' = force_mode, snap_key' = snap_key,
      snap_valid' = snap_valid, snap_hash' = snap_hash, snap_in_mtime' = snap_in_mtime,
      last_was_hit' = last_was_hit, last_native_links' = last_native_links,
    }
  }

  action step = any {
    nondet force = Set(false, true).oneOf()
    startBundleBuild(force),
    finishNativeLink,
    cleanLibdir,
    dlopenCurrentBundle,
    nondet m = MODS.oneOf()
    mutateObj(m),
    nondet m = MODS.oneOf()
    nondet v = Set(0, 1, 2).oneOf()
    mutateLinkerInfo(m, v),
    mutateLdFlags,
    switchLibdirTag,
  }

  // Core Safety Invariants
  val inv_BundleKeyCompleteSoundness: bool =
    (phase == "Done" and not(snap_raced)) implies (disk_present and disk_hash == curTrueHash)

  val inv_BundleHitZeroNativeLinkAndSingleLease: bool =
    cas_store_count <= 1 and active_leases <= 1 and
    (last_was_hit implies last_native_links == 0)

  val inv_BundleAtomicFreshInodeWritableAndCausalMtime: bool =
    not(mutated_mapped_inode) and
    (disk_present implies (disk_writable and not(disk_hardlinked_cas))) and
    ((phase == "Done" and not(snap_raced)) implies (disk_mtime >= input_mtime))

  val inv_BundleForceBypass: bool =
    (phase == "Done" and force_mode) implies (not(last_was_hit) and last_native_links == 1)

  val inv_BundleNoMidLinkInputRaceCommit: bool =
    cas_manifests.keys().forall(k => cas_manifests.get(k).bundle_hash == k)

  val inv_BundleNoDanglingManifest: bool =
    cas_manifests.keys().forall(k => cas_manifests.get(k).blob_present)

  val inv_BundleLinkerInfoRequired: bool =
    cas_manifests.keys().forall(k => ((k / 10) % 10) > 0 and (k % 10) > 0)

  val inv_All: bool =
    inv_BundleKeyCompleteSoundness and
    inv_BundleHitZeroNativeLinkAndSingleLease and
    inv_BundleAtomicFreshInodeWritableAndCausalMtime and
    inv_BundleForceBypass and
    inv_BundleNoMidLinkInputRaceCommit and
    inv_BundleNoDanglingManifest and
    inv_BundleLinkerInfoRequired
}

module unified_bundle_link_cas_pos {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 0).*
}

module unified_bundle_link_cas_sim {
  import unified_bundle_link_cas(MAX_TIME = 30, FAULT_MODE = 0).*
}

module M1_OmitLinkerInfoFromKey {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 1).*
}

module M2_OmitLdFlagsOrStaticArchiveFromKey {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 2).*
}

module M3_OmitLibdirTagFromKey {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 3).*
}

module M4_SkipForceBypass {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 4).*
}

module M5_CommitMidLinkInputRace {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 5).*
}

module M6_OverwriteInPlaceMappedInode {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 6).*
}

module M7_PreserveOldMtimeOnMaterialize {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 7).*
}

module M8_PublishManifestWithoutBlob {
  import unified_bundle_link_cas(MAX_TIME = 5, FAULT_MODE = 8).*
}
