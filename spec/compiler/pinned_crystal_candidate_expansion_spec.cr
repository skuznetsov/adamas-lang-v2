require "../spec_helper"
require "../../src/adamas_v2/compiler/pinned_crystal_candidate_expansion"

include AdamasV2::PinnedCrystalCandidate

describe CrystalPathExpansion do
  it "ports executable shard expansion order including the nested path" do
    CrystalPathExpansion.candidates("foo/bar/baz").should eq([
      "foo/bar/baz.cr",
      "foo/src/bar/baz.cr",
      "foo/src/foo/bar/baz.cr",
      "foo/bar/baz/baz.cr",
      "foo/src/bar/baz/bar/baz.cr",
      "foo/src/foo/bar/baz/bar/baz.cr",
    ])
  end

  it "adds .cr only to the direct first candidate and preserves suffixed nested spellings" do
    CrystalPathExpansion.candidates("foo").should eq([
      "foo.cr",
      "foo/foo.cr",
      "foo/src/foo.cr",
    ])

    CrystalPathExpansion.candidates("foo/bar/baz.cr").should eq([
      "foo/bar/baz.cr",
      "foo/src/bar/baz.cr",
      "foo/src/foo/bar/baz.cr",
      "foo/bar/baz.cr/baz.cr",
      "foo/src/bar/baz.cr/bar/baz.cr",
      "foo/src/foo/bar/baz.cr/bar/baz.cr",
    ])
  end

  it "guards wildcard and relative spellings without filesystem access" do
    CrystalPathExpansion.candidates("foo/*").should be_a(CandidateRefusal)
    CrystalPathExpansion.candidates("./foo").should be_a(CandidateRefusal)
  end
end

describe CandidateResolver do
  it "keeps earlier-root expansion priority over a later-root direct match" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])
    lookup = ImmutableCandidateStateLookup.new(
      ["pin-lib", "pin-src"],
      [
        InventoryRow.new("pin-lib", "foo", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar/baz", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar/baz/bar", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar/baz/bar/baz.cr", InventoryKind::File),
        InventoryRow.new("pin-src", "foo", InventoryKind::Directory),
        InventoryRow.new("pin-src", "foo/bar", InventoryKind::Directory),
        InventoryRow.new("pin-src", "foo/bar/baz.cr", InventoryKind::File),
      ],
    )

    result = CandidateResolver.resolve("foo/bar/baz", roots, lookup)
    result.should be_a(CandidateMatch)
    result.as(CandidateMatch).search_root_id.should eq("pin-lib")
    result.as(CandidateMatch).origin_relative_path.should eq("foo/src/bar/baz/bar/baz.cr")
    result.as(CandidateMatch).expansion_ordinal.should eq(4)
  end

  it "refuses an earlier-root symlink shadow instead of using a later direct file" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])
    lookup = ImmutableCandidateStateLookup.new(
      ["pin-lib", "pin-src"],
      [
        InventoryRow.new("pin-lib", "foo", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar/baz", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar/baz/bar", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src/bar/baz/bar/baz.cr", InventoryKind::Symlink),
        InventoryRow.new("pin-src", "foo", InventoryKind::Directory),
        InventoryRow.new("pin-src", "foo/bar", InventoryKind::Directory),
        InventoryRow.new("pin-src", "foo/bar/baz.cr", InventoryKind::File),
      ],
    )

    result = CandidateResolver.resolve("foo/bar/baz", roots, lookup)
    result.should be_a(CandidateRefusal)
    result.as(CandidateRefusal).code.should eq(CandidateRefusalCode::SymlinkShadow)
  end

  it "refuses a symlinked earlier ancestor instead of using a later direct file" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])
    lookup = ImmutableCandidateStateLookup.new(
      ["pin-lib", "pin-src"],
      [
        InventoryRow.new("pin-lib", "foo", InventoryKind::Directory),
        InventoryRow.new("pin-lib", "foo/src", InventoryKind::Symlink),
        InventoryRow.new("pin-src", "foo", InventoryKind::Directory),
        InventoryRow.new("pin-src", "foo/bar", InventoryKind::Directory),
        InventoryRow.new("pin-src", "foo/bar/baz.cr", InventoryKind::File),
      ],
    )

    result = CandidateResolver.resolve("foo/bar/baz", roots, lookup)
    result.should be_a(CandidateRefusal)
    result.as(CandidateRefusal).code.should eq(CandidateRefusalCode::BlockedPath)
  end

  it "rejects an inventory that omits a leaf's directory ancestry" do
    expect_raises(ArgumentError, "complete inventory row lacks an explicit directory ancestor") do
      ImmutableCandidateStateLookup.new(
        ["pin-lib"],
        [InventoryRow.new("pin-lib", "foo/bar.cr", InventoryKind::File)],
      )
    end
  end

  it "distinguishes absence in a complete root from an unknown root" do
    complete = ImmutableCandidateStateLookup.new(["pin-lib"], [] of InventoryRow)
    complete.state("pin-lib", "json.cr").should eq(CandidatePathState::Absent)
    complete.state("pin-src", "json.cr").should eq(CandidatePathState::Unknown)

    roots = SearchRootVector.new([SearchRoot.new("pin-src", "pin-src")])
    result = CandidateResolver.resolve("json", roots, complete)
    result.should be_a(CandidateRefusal)
    result.as(CandidateRefusal).code.should eq(CandidateRefusalCode::IncompleteInventory)
  end

  it "appends only the first present target alias and retains its physical origin" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])
    states = TargetRootVector.new([
      TargetRootCandidate.new("pin-lib", "lib_c/aarch64-darwin", TargetPathState::Absent),
      TargetRootCandidate.new("pin-src", "lib_c/aarch64-darwin", TargetPathState::PresentDirectory),
    ])

    result = CandidateResolver.append_target_root_once(roots, states)
    result.should be_a(SearchRootVector)
    vector = result.as(SearchRootVector)
    vector.size.should eq(3)
    vector[2].search_root_id.should eq("target-lib-c:pin-src")
    vector[2].origin_root_id.should eq("pin-src")
  end

  it "does not duplicate an already-present physical search root" do
    root = SearchRoot.new("pin-src-target", "pin-src", "lib_c/aarch64-darwin")
    roots = SearchRootVector.new([root])
    states = TargetRootVector.new([
      TargetRootCandidate.new("pin-src-target", "lib_c/aarch64-darwin", TargetPathState::PresentDirectory),
    ])

    result = CandidateResolver.append_target_root_once(roots, states)
    result.should be_a(SearchRootVector)
    result.as(SearchRootVector).size.should eq(1)
  end

  it "isolates copied identifiers from caller and getter backing-byte mutation" do
    source_root_id = String.new("pin-lib".to_slice)
    root = SearchRoot.new(source_root_id, source_root_id)
    source_root_id.to_unsafe[0] = 'X'.ord.to_u8
    root.search_root_id.should eq("pin-lib")
    root.origin_root_id.should eq("pin-lib")

    exposed_root_id = root.search_root_id
    exposed_root_id.to_unsafe[0] = 'Y'.ord.to_u8
    root.search_root_id.should eq("pin-lib")
    exposed_origin_id = root.origin_root_id
    exposed_origin_id.to_unsafe[0] = 'Y'.ord.to_u8
    root.origin_root_id.should eq("pin-lib")

    roots = [root]
    vector = SearchRootVector.new(roots)
    roots.clear
    vector.size.should eq(1)

    relative_path = String.new("json.cr".to_slice)
    row = InventoryRow.new("pin-lib", relative_path, InventoryKind::File)
    relative_path.to_unsafe[0] = 'X'.ord.to_u8
    exposed_path = row.relative_path
    exposed_path.to_unsafe[0] = 'Y'.ord.to_u8
    exposed_origin = row.origin_root_id
    exposed_origin.to_unsafe[0] = 'Y'.ord.to_u8
    complete_root_ids = ["pin-lib"]
    lookup = ImmutableCandidateStateLookup.new(complete_root_ids, [row])
    complete_root_ids.clear
    lookup.state("pin-lib", "json.cr").should eq(CandidatePathState::RegularFile)

    target_path = String.new("lib_c/aarch64-darwin".to_slice)
    target = TargetRootCandidate.new("pin-src", target_path, TargetPathState::PresentDirectory)
    target_path.to_unsafe[0] = 'X'.ord.to_u8
    exposed_target_path = target.origin_relative_path
    exposed_target_path.to_unsafe[0] = 'Y'.ord.to_u8
    target.origin_relative_path.should eq("lib_c/aarch64-darwin")

    match = CandidateMatch.new("pin-lib", "pin-lib", "foo.cr", 0)
    exposed_match_path = match.origin_relative_path
    exposed_match_path.to_unsafe[0] = 'Y'.ord.to_u8
    match.origin_relative_path.should eq("foo.cr")
  end

  it "returns not found only after every candidate in complete roots is absent" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib")])
    complete_lookup = ImmutableCandidateStateLookup.new(["pin-lib"], [] of InventoryRow)

    result = CandidateResolver.resolve("json", roots, complete_lookup)
    result.should be_a(CandidateNotFound)
  end

  it "refuses an unknown target state instead of treating it as absent" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib")])
    states = TargetRootVector.new([
      TargetRootCandidate.new("pin-lib", "lib_c/aarch64-darwin", TargetPathState::Unknown),
    ])

    result = CandidateResolver.append_target_root_once(roots, states)
    result.should be_a(CandidateRefusal)
    refusal = result.as(CandidateRefusal)
    refusal.code.should eq(CandidateRefusalCode::TargetProfileUnknown)
    refusal.search_root_id.should eq("pin-lib")
    refusal.origin_relative_path.should eq("lib_c/aarch64-darwin")
  end

  it "refuses a blocked earlier target candidate instead of selecting a later target" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])
    states = TargetRootVector.new([
      TargetRootCandidate.new("pin-lib", "lib_c/aarch64-darwin", TargetPathState::Blocked),
      TargetRootCandidate.new("pin-src", "lib_c/aarch64-darwin", TargetPathState::PresentDirectory),
    ])

    result = CandidateResolver.append_target_root_once(roots, states)
    result.should be_a(CandidateRefusal)
    refusal = result.as(CandidateRefusal)
    refusal.code.should eq(CandidateRefusalCode::BlockedPath)
    refusal.search_root_id.should eq("pin-lib")
  end

  it "refuses target candidate vectors with the wrong shape or root identity" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])
    wrong_size = TargetRootVector.new([
      TargetRootCandidate.new("pin-lib", "lib_c/aarch64-darwin", TargetPathState::Absent),
    ])
    wrong_identity = TargetRootVector.new([
      TargetRootCandidate.new("other-root", "lib_c/aarch64-darwin", TargetPathState::Absent),
      TargetRootCandidate.new("pin-src", "lib_c/aarch64-darwin", TargetPathState::Absent),
    ])

    size_result = CandidateResolver.append_target_root_once(roots, wrong_size)
    size_result.should be_a(CandidateRefusal)
    size_result.as(CandidateRefusal).code.should eq(CandidateRefusalCode::TargetProfileMismatch)

    identity_result = CandidateResolver.append_target_root_once(roots, wrong_identity)
    identity_result.should be_a(CandidateRefusal)
    identity_result.as(CandidateRefusal).code.should eq(CandidateRefusalCode::TargetProfileMismatch)
  end

  it "checks trailing target root identity before selecting an earlier present alias" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])
    states = TargetRootVector.new([
      TargetRootCandidate.new("pin-lib", "lib_c/aarch64-darwin", TargetPathState::PresentDirectory),
      TargetRootCandidate.new("other-root", "lib_c/aarch64-darwin", TargetPathState::Unknown),
    ])

    result = CandidateResolver.append_target_root_once(roots, states)
    result.should be_a(CandidateRefusal)
    result.as(CandidateRefusal).code.should eq(CandidateRefusalCode::TargetProfileMismatch)
  end

  it "keeps the first present target when later correctly bound candidates are unknown or blocked" do
    roots = SearchRootVector.new([SearchRoot.new("pin-lib", "pin-lib"), SearchRoot.new("pin-src", "pin-src")])

    present_then_unknown = TargetRootVector.new([
      TargetRootCandidate.new("pin-lib", "lib_c/aarch64-darwin", TargetPathState::PresentDirectory),
      TargetRootCandidate.new("pin-src", "lib_c/aarch64-darwin", TargetPathState::Unknown),
    ])
    unknown_result = CandidateResolver.append_target_root_once(roots, present_then_unknown)
    unknown_result.should be_a(SearchRootVector)
    unknown_vector = unknown_result.as(SearchRootVector)
    unknown_vector.size.should eq(3)
    unknown_vector[2].search_root_id.should eq("target-lib-c:pin-lib")

    present_then_blocked = TargetRootVector.new([
      TargetRootCandidate.new("pin-lib", "lib_c/aarch64-darwin", TargetPathState::PresentDirectory),
      TargetRootCandidate.new("pin-src", "lib_c/aarch64-darwin", TargetPathState::Blocked),
    ])
    blocked_result = CandidateResolver.append_target_root_once(roots, present_then_blocked)
    blocked_result.should be_a(SearchRootVector)
    blocked_vector = blocked_result.as(SearchRootVector)
    blocked_vector.size.should eq(3)
    blocked_vector[2].search_root_id.should eq("target-lib-c:pin-lib")
  end
end
