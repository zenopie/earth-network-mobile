import BigInt
import Foundation

/// The domain-tagged Poseidon2 derivations of the chain's zk/privacy, which
/// the Noir privacy_core recomputes in-proof. Ports `privacy/zk/Privacy.kt`;
/// every function must match its Go twin bit for bit (the golden vectors in
/// EarthCoreTests pin them to output of the chain's own code): a divergence
/// makes every proof fail, or makes the wallet miss its own notes.
public enum PrivacyHash {
    public static let tagID = tag("earth.id")
    public static let tagOwner = tag("earth.owner")
    public static let tagLeaf = tag("earth.leaf")
    public static let tagSN = tag("earth.sn")
    // The identity tree's succession leaf (circuits/move): the chain's record that one identity succeeded another under one passport.
    public static let tagSucc = tag("earth.succ")
    public static let tagPC = tag("earth.pc")
    public static let tagCM = tag("earth.cm")
    public static let tagNF = tag("earth.nf")
    public static let tagReg = tag("earth.reg")
    public static let tagAsset = tag("earth.asset")
    public static let tagSignal = tag("earth.signal")
    public static let tagBytes = tag("earth.bytes")
    public static let tagScope = tag("earth.scope")
    /// A registration's referrer: H(TAG_AFFILIATE, Bytes(handle)).
    public static let tagAffiliate = tag("earth.affiliate")
    /// The opening of the referral note the chain mints to a referrer handle's address.
    public static let tagReferral = tag("earth.referral")
    // The stake note tree (x/shieldedstaking, circuits/stake).
    public static let tagStake = tag("earth.stake")
    public static let tagSPC = tag("earth.spc")
    public static let tagSNF = tag("earth.snf")
    public static let tagOTag = tag("earth.otag") // retired (Groundworks positions); never reuse
    public static let tagGW = tag("earth.gw")
    // The stake nullifier indexed tree and stake votes (circuits/vote, ORCHARD_DESIGN 3.4, 8.5).
    public static let tagSNFL = tag("earth.snfl")
    public static let tagVNF = tag("earth.vnf")
    public static let tagVPad = tag("earth.vpad")
    // Stake note slash labels and the slash debt tree (circuits/stake, circuits/vote; ORCHARD_DESIGN 3.3, 3.5).
    public static let tagSLabel = tag("earth.slabel")
    public static let tagDebtL = tag("earth.debtl")
    // Wallet-defined (PRIVACY_FORMATS.md 6): the registration record's and an unlock memo's tags.
    public static let tagRecTag = tag("earth.rectag")
    public static let tagUnlockTag = tag("earth.unlocktag") // retired (position unlock records); never reuse
    // Wallet-defined (PRIVACY_FORMATS.md 6): a handle or caretaker state record's tag.
    public static let tagStateTag = tag("earth.statetag")

    /// The fee asset, privacy_core::ASSET_ERTH.
    public static let assetErth: Fr = assetID("uerth")

    private static func tag(_ s: String) -> Fr { Fr(BigUInt(Data(s.utf8))) }

    public static func h(_ xs: Fr...) -> Fr { Poseidon2.hash(xs) }

    public static func u64(_ v: UInt64) -> Fr { Fr(v) }

    public static func idc(_ idSecret: Fr) -> Fr { h(tagID, idSecret) }

    public static func ownerPK(akX: Fr, akY: Fr, nk: Fr) -> Fr { h(tagOwner, akX, akY, nk) }

    public static func ownerPK(ak: Grumpkin.Point, nk: Fr) -> Fr { h(tagOwner, ak.x, ak.y, nk) }

    /// H(TAG_LEAF, idc, dsc_key, country, activated_at, predecessor_at):
    /// predecessor_at is the time of the switch or re-entry that made the
    /// leaf (its activated_at), 0 for a passport never registered before.
    public static func identityLeaf(idc: Fr, dscKey: Fr, country: Fr, activatedAt: UInt64, predecessorAt: UInt64) -> Fr {
        h(tagLeaf, idc, dscKey, country, u64(activatedAt), u64(predecessorAt))
    }

    /// H(TAG_SUCC, idc_old, idc_new): the leaf the chain appends right after
    /// idc_new's identity leaf when a passport last registered to idc_old
    /// registers to idc_new (a switch, or a re-entry). Never zeroed; a move
    /// proof (circuits/move) shows one.
    public static func successionLeaf(idcOld: Fr, idcNew: Fr) -> Fr { h(tagSucc, idcOld, idcNew) }

    /// ISO 3166-1 alpha-2 as two big-endian ASCII bytes; anything else is 0 (unknown).
    public static func countryField(_ cc: String) -> Fr {
        let b = Array(cc.utf8)
        guard b.count == 2, (65 ... 90).contains(b[0]), (65 ... 90).contains(b[1]) else { return .zero }
        return Fr(UInt64(b[0]) << 8 | UInt64(b[1]))
    }

    public static func scopeNullifier(idSecret: Fr, scope: Fr) -> Fr { h(tagSN, idSecret, scope) }

    public static func pc(ownerPK: Fr, rho: Fr, rcm: Fr) -> Fr { h(tagPC, ownerPK, rho, rcm) }

    public static func cm(asset: Fr, value: UInt64, pc: Fr) -> Fr { h(tagCM, asset, u64(value), pc) }

    /// position is a u32 in the circuit.
    public static func nf(nk: Fr, rho: Fr, position: UInt64) -> Fr {
        precondition(position <= 0xffff_ffff, "position is a u32")
        return h(tagNF, nk, rho, u64(position))
    }

    /// A stake note's hidden owner: H(TAG_SPC, owner_pk, rho, rcm).
    public static func stakePC(ownerPK: Fr, rho: Fr, rcm: Fr) -> Fr { h(tagSPC, ownerPK, rho, rcm) }

    /// A stake note: H(TAG_STAKE, AssetID(stake denom), amount, spc, label),
    /// label 0 for an ordinary note or `stakeLabel` of the redelegation whose
    /// exposure it holds (ORCHARD_DESIGN 3.3).
    public static func stakeCM(asset: Fr, amount: UInt64, spc: Fr, label: Fr) -> Fr { h(tagStake, asset, u64(amount), spc, label) }

    /// A stake note's slash label: H(TAG_SLABEL, move_key, move_time,
    /// exposed). The note holds `exposed` derth a redelegation credited
    /// (`moveKey`: its credit nullifier; `moveTime`: the unix seconds it
    /// named) while a slash of its source may still cut it.
    public static func stakeLabel(moveKey: Fr, moveTime: UInt64, exposed: UInt64) -> Fr { h(tagSLabel, moveKey, u64(moveTime), u64(exposed)) }

    /// A slash debt tree leaf: H(TAG_DEBTL, key, next_key, next_index, retained), next_index a u32.
    public static func debtLeaf(key: Fr, nextKey: Fr, nextIndex: UInt64, retained: UInt64) -> Fr {
        precondition(nextIndex <= 0xffff_ffff, "next_index is a u32")
        return h(tagDebtL, key, nextKey, u64(nextIndex), u64(retained))
    }

    /// A stake note's nullifier: H(TAG_SNF, nk, rho, position), position a u32.
    public static func stakeNF(nk: Fr, rho: Fr, position: UInt64) -> Fr {
        precondition(position <= 0xffff_ffff, "position is a u32")
        return h(tagSNF, nk, rho, u64(position))
    }

    /// A stake nullifier tree leaf: H(TAG_SNFL, value, next_value, next_index), next_index a u32.
    public static func nfLeaf(value: Fr, nextValue: Fr, nextIndex: UInt64) -> Fr {
        precondition(nextIndex <= 0xffff_ffff, "next_index is a u32")
        return h(tagSNFL, value, nextValue, u64(nextIndex))
    }

    /// A stake note's vote nullifier on a proposal: H(TAG_VNF, nk, rho, position, proposal_id).
    public static func voteNF(nk: Fr, rho: Fr, position: UInt64, proposalID: UInt64) -> Fr {
        precondition(position <= 0xffff_ffff, "position is a u32")
        return h(tagVNF, nk, rho, u64(position), u64(proposalID))
    }

    /// An unused vote slot's padding nullifier: H(TAG_VPAD, nk, r, proposal_id),
    /// r fresh random per vote. Looks like a `voteNF` and never equals one.
    public static func votePadNF(nk: Fr, r: Fr, proposalID: UInt64) -> Fr {
        h(tagVPad, nk, r, u64(proposalID))
    }

    /// A stake note's Groundworks tag: H(TAG_GW, nk, rho), the key the chain
    /// stores its vote under (privacy_core::stake_gw).
    public static func stakeGW(nk: Fr, rho: Fr) -> Fr { h(tagGW, nk, rho) }

    public static func assetID(_ denom: String) -> Fr {
        let b = Data(denom.utf8)
        return Poseidon2.hash([tagAsset, u64(UInt64(b.count))] + chunks31(b))
    }

    /// H(TAG_BYTES, len(b), 31-byte big-endian chunks...).
    public static func bytes(_ b: Data) -> Fr {
        Poseidon2.hash([tagBytes, u64(UInt64(b.count))] + chunks31(b))
    }

    public static func bytes(_ s: String) -> Fr { bytes(Data(s.utf8)) }

    private static func chunks31(_ b: Data) -> [Fr] {
        let a = [UInt8](b)
        var out: [Fr] = []
        var i = 0
        while i < a.count {
            let j = min(i + 31, a.count)
            out.append(Fr(BigUInt(Data(a[i ..< j]))))
            i = j
        }
        return out
    }

    /// H(TAG_SIGNAL, Bytes(msg_type), Bytes(chain_id), fields...).
    public static func signal(msgType: String, chainID: String, fields: [Fr]) -> Fr {
        Poseidon2.hash([tagSignal, bytes(msgType), bytes(chainID)] + fields)
    }

    public static func scope(_ kind: String, _ args: Fr...) -> Fr {
        Poseidon2.hash([tagScope, bytes(kind)] + args)
    }

    public static func claimScope(day: UInt64) -> Fr { scope("claim", u64(day)) }
    public static func caretakerScope() -> Fr { scope("caretaker") }
    public static func handleScope() -> Fr { scope("handle") }
    public static func proposalScope(proposalID: UInt64, round: UInt64) -> Fr { scope("proposal", u64(proposalID), u64(round)) }
    public static func removalScope(ballotID: UInt64) -> Fr { scope("removal", u64(ballotID)) }
    public static func proposeRemovalScope(optionID: UInt64, day: UInt64) -> Fr { scope("propose_removal", u64(optionID), u64(day)) }

    /// Caller-isolated CosmWasm contract membership scope (chain `zk/privacy.AppScope`):
    /// `Scope("app", Bytes(contractAddr), Bytes(appScope))`.
    public static func appScope(contract: String, appScope: Data) -> Fr {
        scope("app", bytes(contract), bytes(appScope))
    }

    /// Caller- and chain-bound CosmWasm contract membership signal (chain `zk/privacy.AppSignal`):
    /// `H(TAG_SIGNAL, Bytes("earth.app"), Bytes(chainID), Bytes(contractAddr), Bytes(payload))`.
    public static func appSignal(chainID: String, contract: String, payload: Data) -> Fr {
        h(tagSignal, bytes("earth.app"), bytes(chainID), bytes(contract), bytes(payload))
    }

    /// The passport proof's `address` input:
    /// H(TAG_REG, Bytes(chain_id), idc, pc_anml, Bytes(ct_anml), pc_erth, Bytes(ct_erth), affiliate).
    /// The chain id keeps a registration seen on one network
    /// from being replayed onto another.
    public static func registrationBinding(chainID: String, idc: Fr, pcAnml: Fr, ctAnml: Data, pcErth: Fr, ctErth: Data, affiliate: Fr) -> Fr {
        h(tagReg, bytes(Data(chainID.utf8)), idc, pcAnml, bytes(ctAnml), pcErth, bytes(ctErth), affiliate)
    }

    /// The registration binding's affiliate field for a referrer named by
    /// handle: H(TAG_AFFILIATE, Bytes(handle)). A registration naming no
    /// referrer carries 0. The chain makes the referral note itself
    /// (`referralOpening`), so the handle is all the registrant binds.
    public static func affiliateField(handle: String) -> Fr {
        h(tagAffiliate, bytes(Data(handle.utf8)))
    }

    /// The (rho, rcm) of the referral note a registration mints to its
    /// referrer handle's owner_pk (chain zk/privacy.ReferralOpening):
    /// H(TAG_REFERRAL, nullifier, leaf_index, 0) and (..., 1), nullifier the
    /// passport nullifier, leaf_index the new identity leaf's. Public: the
    /// mint event carries them.
    public static func referralOpening(nullifier: Fr, leafIndex: UInt64) -> (rho: Fr, rcm: Fr) {
        (h(tagReferral, nullifier, u64(leafIndex), u64(0)), h(tagReferral, nullifier, u64(leafIndex), u64(1)))
    }

    /// The membership bound that bounds nothing (max_activation / max_predecessor): 2^63 - 1.
    public static let noBound: UInt64 = UInt64(Int64.max)
}
