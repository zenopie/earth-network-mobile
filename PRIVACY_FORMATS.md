# Privacy formats

The byte-level and behavioural specification of Earth Wallet's private side
(Android, iOS; the web app and extension must match the formats) for
**earth-3** (Orchard-grade viewing keys `erthfvk1`/`erthivk1`/`erthovk1`,
per-tx payment disclosures `erthpay1`, Grumpkin re-randomized
spend-authorization signatures, 80-byte `out_ciphertext` outgoing recovery,
and anonymous CosmWasm execution via `MsgExecuteContractPrivate`).

**Who defines what.** The chain (x/shielded, x/personhood, x/assembly,
x/shieldedstaking, x/dex; `zk/privacy`, `zk/orchard`, `zk/indexed`,
`zk/debt`; ORCHARD_DESIGN.md) pins every hash, tag, commitment, nullifier,
sighash, bundle and proof layout and the public ciphertext lengths; the
clients reproduce those byte for byte. What the chain never sees (keys,
note plaintexts, memo records, the stake ciphertext's
contents, the vote weight rule) is defined by the wallet, here. Every
section is marked **[chain]**, **[wallet]** or **[shared]** (a canonical
format the chain and the web app also implement).

**Ground truth.** Chain-pinned values are tested against vectors generated
from the chain's own Go code: `tools/privacyvectors/gen.sh <chain
checkout> [ref]` writes `android/app/src/test/resources/privacy/vectors.json`
(and `dex_amm.json`, the action/membership fixtures) and the identical iOS
copy. The stake-vintage vectors (§15) come from
`tools/privacyvectors/gen-vintages.sh <chain checkout> [ref]`
(`vintage_vectors.json`, Android `VintagesTest`); iOS generates its own from
the same chain code (`ios/EarthCore/Scripts/vintagevectors`).
Wallet-defined formats are pinned by golden tests on both platforms
(Android `KeysAndNotesTest`, `BlindNoteTest`, `RestoreTest`,
`HandleOwnershipTest`, `DenomsTest`, `DexTest`; iOS `KeysAndNotesTests`,
`BlindNoteTests`, `RestoreTests`, `HandlesTests`, `DenomTests`, `DexTests`). The circuits are in
`circuits/{action,stake,vote,membership,move,claim,lean_poa_*}`; a circuit `main()`'s
`pub` parameters, in order, are its public inputs.

## Contents

1. Primitives and domain tags
2. Keys
3. Shielded address
4. Pool notes
5. Note ciphertexts
6. Memo records (value-0 pool notes)
7. Stake notes, labels, Groundworks tags
8. Trees
9. Circuits: public-input order and witnesses
10. Bundles
11. Private transactions
12. Messages
13. Registration
14. Handles, caretaker split, identity moves
15. Staking
16. Assembly and dex
17. Indexer
18. Verification against the chain
19. Sync and restore
20. Wallet behaviour
21. Off-device parity

## 1. Primitives and domain tags

**[chain]** p is the BN254 scalar modulus. A field element on the wire is
exactly 32 bytes big-endian and below p (`Fr.fromBytes` refuses anything
else, as the chain's `FieldFromBytes` does).

- **H** is Poseidon2 over BN254 (t = 4, d = 5, 8 full + 56 partial rounds),
  the sponge of noir-lang/poseidon v0.3.0 (`Poseidon2::hash`) = the chain's
  `zk/poseidon2.Hash`: rate 3, IV = len << 64 in the capacity slot, one
  element squeezed after a final duplex. The length is absorbed, so hashes
  of different arity cannot collide.
- **Tag(s)** = the ASCII bytes of s read as one big-endian integer.
- **U64(v)** = v as a field element (unsigned).
- **Bytes(b)** = H(TAG_BYTES, U64(len b), b in 31-byte big-endian chunks…);
  Bytes of nothing is H(TAG_BYTES, 0).
- **AssetID(denom)** = H(TAG_ASSET, U64(len), 31-byte chunks of the UTF-8
  denom…). AssetID("uerth") = `0ad44a14c7205c61e39db2c64b79005ffb14a2a927977e8cda2208be2e3fe54c`
  (`privacy_core::ASSET_ERTH`); vectors `asset_ids`.
- **Scope(kind, args…)** = H(TAG_SCOPE, Bytes(kind), args…). Scopes in use:
  `Scope("claim", U64(day))`, `Scope("caretaker")`, `Scope("handle")`,
  `Scope("proposal", U64(id), U64(round))`, `Scope("removal", U64(ballot_id))`,
  `Scope("propose_removal", U64(option_id), U64(day))` (vectors `scopes`).
- **Signal(type_url, chain_id, fields…)** = H(TAG_SIGNAL, Bytes(type_url),
  Bytes(chain_id), fields…).
- **Country** = the ISO 3166-1 alpha-2's two ASCII bytes big-endian ("DE" =
  0x4445); 0 = unknown.
- Merkle trees are depth 32, node = H(left, right), empty leaf 0 (§8).

**Domain tags.** Chain tags (all in `privacy_core` or `zk/orchard`, vectors
`tags`):

| tag | string | use |
| --- | --- | --- |
| TAG_ID | `earth.id` | idc |
| TAG_OWNER | `earth.owner` | owner_pk |
| TAG_LEAF | `earth.leaf` | identity leaf |
| TAG_SN | `earth.sn` | scope nullifier |
| TAG_PC | `earth.pc` | pool note owner commitment |
| TAG_CM | `earth.cm` | pool note commitment |
| TAG_NF | `earth.nf` | pool note nullifier |
| TAG_REG | `earth.reg` | registration binding |
| TAG_ASSET | `earth.asset` | AssetID |
| TAG_BYTES | `earth.bytes` | Bytes |
| TAG_SCOPE | `earth.scope` | Scope |
| TAG_SIGNAL | `earth.signal` | sighash / Signal |
| TAG_AFFILIATE | `earth.affiliate` | registration affiliate field |
| TAG_REFERRAL | `earth.referral` | referral note opening |
| TAG_STAKE | `earth.stake` | stake note commitment |
| TAG_SPC | `earth.spc` | stake note owner commitment |
| TAG_SNF | `earth.snf` | stake note nullifier |
| TAG_GW | `earth.gw` | stake note Groundworks tag (§7) |
| TAG_SNFL | `earth.snfl` | stake nullifier tree leaf |
| TAG_VNF | `earth.vnf` | stake vote nullifier |
| TAG_VPAD | `earth.vpad` | padding vote nullifier of an unused vote slot |
| TAG_SLABEL | `earth.slabel` | stake note slash label |
| TAG_DEBTL | `earth.debtl` | slash debt tree leaf |
| TAG_GEN | `earth.gen` | Grumpkin value base |
| TAG_CV_R | `earth.cv.r` | value-commitment randomness base R |
| TAG_BUNDLE | `earth.bundle` | bundle digest |
| TAG_BSIG | `earth.bsig` | binding-signature challenge |
| TAG_SPEND_G | `earth.spend.g` | Grumpkin spend-authorization base `G_SPEND` |
| TAG_SASIG | `earth.sasig` | spend-authorization signature challenge |

Wallet tags and labels (**[wallet]**):

| string | kind | use |
| --- | --- | --- |
| `earth.privacy.v1` | HMAC-SHA512 key | key derivation (§2) |
| `id_secret`, `nk`, `ek`, `ask`, `ovk` | HMAC labels | key derivation (§2) |
| `earth.note.v1` | HKDF salt | v1 note ciphertext (§5) |
| `earth.note.v2` | HKDF salt | v2 blind ciphertext (§5) **[shared]** |
| `earth.out.v1` | HKDF salt | outgoing recovery ciphertext `out_ciphertext` (§5) **[shared]** |
| `earth.stake.v2` | HKDF salt | wallet stake ciphertext (§5) |
| `earth.rectag` | field tag | registration record tag (§6) |
| `earth.statetag` | field tag | state record tag (§6) |
| `earth-gas-pow/v1` | ASCII prefix | gas grant proof of work (§13) |

## 2. Keys

**[wallet]** From the BIP-39 seed (empty passphrase), BIP-32 hardened
derivation on a purpose of its own with per-account index `a` (default `0`; no Cosmos account key is reused):

    m/2026'/118'/a'/0'   id_secret
    m/2026'/118'/a'/1'   nk
    m/2026'/118'/a'/2'   ek (x25519)
    m/2026'/118'/a'/3'   ask (Grumpkin spend-auth scalar, mod n_grumpkin, non-zero)
    m/2026'/118'/a'/4'   ovk (32-byte outgoing viewing key)

For each, with k the child's 32-byte private key:

    s = HMAC-SHA512(key = "earth.privacy.v1", data = label || k)
    id_secret = s mod p            (label "id_secret")
    nk        = s mod p            (label "nk")
    ek        = s[0..32]           (label "ek"; X25519 clamps it)
    ask       = s mod n_grumpkin   (label "ask"; if 0, set to 1)
    ovk       = s[0..32]           (label "ovk")

**[chain]** `ak = ask · G_SPEND`, `idc = H(TAG_ID, id_secret)`, `owner_pk = H(TAG_OWNER, ak.x, ak.y, nk)`.
`G_SPEND = HashToPoint("earth.spend.g", 0)` is the canonical Grumpkin spend-authorization base.
Spend authorization: each private spend / stake / vote randomizes `ak` with fresh `alpha ∈ Fr_grumpkin` as `rk = ak + alpha · G_SPEND`, `rsk = (ask + alpha) mod n_grumpkin`, and signs the sighash with Schnorr over Grumpkin (`c = H(TAG_SASIG, Rn.x, Rn.y, rk.x, rk.y, sighash)`). Viewing keys hold `ak` (public) and never `ask`, so a viewing key can scan incoming/outgoing notes and verify nullifiers without ever being able to sign a spend.

**Identity generations [wallet].** The chain registers each idc once (§13,
error 1130), and a registration lasts a year, so a wallet needs a new
identity secret for every registration after its first (a re-entry after a
lapse, a fresh identity). Generation g of the one phrase, with k the
identity child's private key above (m/2026'/118'/0'/0'):

    id_secret_0 = HMAC-SHA512("earth.privacy.v1", "id_secret" || k)              mod p   (the identity above, unchanged)
    id_secret_g = HMAC-SHA512("earth.privacy.v1", "id_secret" || k || u32 BE g)  mod p   (g >= 1)
    idc_g       = H(TAG_ID, id_secret_g)

g is at most 10,000. nk and ek (notes, the shielded address, Groundworks tags)
are the same for every generation: only the identity changes, so funds and
stake never move. A compromised phrase exposes every generation (a new
wallet is the remedy); a generation's secret alone does not expose the
others (HMAC under k). Which generation a wallet acts as and which it
registers next: §13; how a restore finds them: §19.

Nothing else is derived from the mnemonic by a counter except identity
generations (above; the registration records name
theirs, §6): every note the chain mints to the wallet and every stake note
uses fresh random rho and rcm and is found by trial decryption (§19), so a
failed or abandoned attempt never leaves a gap a restore cannot cross.
The seed and the phrase's bytes are zeroed once the keys are derived (the
phrase as an iOS String cannot be); iOS checks every SecRandomCopyBytes
status.

Golden (`KeysAndNotesTest`, cross-checked with an independent Python
derivation), mnemonic `abandon ×11 about`:

    id_secret 059b96926ae7a563f2ddeb6fe425a6ccdd1c267f1d06d92457f1b6dba741fcba
    nk        0a67906d75dbdf06237678494da622b51aab4bcefea0134f5ead80d7c9440b81
    ek_pub    c6327c6004804dce1fd6a876c9c983204cb251507a5da8ae845e52cde8585773
    id_secret_1 1578439fcb7abad1387e5fe1f7a46ad6ed3300186b8f4e0c783ec7a39fc7de87
    id_secret_2 11b2df44a02f56ef93dbe19933e65939c426c7a58ef8d021c14809b2cce04164
    id_secret_3 0aa6bcc31d78717aab7c87ba4b8d88f785842444a48cc229ef673233400bd084

(generations pinned in `IdentityGenerationsTest` / `IdentityGenerationsTests`;
`legal winner … yellow` gives id_secret_1 `155ada956f52baa40ef19cde4bac90f0196a56b1167aaf995d4c1b06f6faf3ea`).

## 3. Shielded address, viewing keys, and payment disclosures

**[shared]** (chain `zk/privacy`, mobile, web, extension; all bech32m without BIP-173's 90-char cap):

| type | HRP | payload bytes | layout |
| --- | --- | --- | --- |
| Shielded address | `erthz` | 65 | `0x01 \|\| owner_pk (32) \|\| ek_pub (32)` |
| Full Viewing Key (FVK) | `erthfvk` | 161 | `0x01 \|\| ak.x (32) \|\| ak.y (32) \|\| nk (32) \|\| ek (32) \|\| ovk (32)` |
| Incoming Viewing Key (IVK) | `erthivk` | 65 | `0x01 \|\| owner_pk (32) \|\| ek (32)` |
| Outgoing Viewing Key (OVK) | `erthovk` | 33 | `0x01 \|\| ovk (32)` |
| Payment Disclosure | `erthpay` | 132 | `0x01 \|\| tx_hash (32) \|\| action_idx (u16 BE) \|\| recipient_payload (65) \|\| esk (32)` |

Decoders refuse other hrps, versions, lengths, mixed case and non-canonical field elements or off-curve `ak`. Golden vectors are pinned in `vectors.json` under `viewing_keys` and `spend_auth`.

A bech32 transparent address (`earth1…`) in a msg is its raw bytes from the
address codec; addresses are lowercase canonical bech32.

## 4. Pool notes

**[chain]**

    pc = H(TAG_PC, owner_pk, rho, rcm)
    cm = H(TAG_CM, AssetID(denom), value, pc)
    nf = H(TAG_NF, nk, rho, position)          position a u32 (the leaf index)

**Amounts.** Every note value and stake amount is a u64 on chain, and the
circuits bound it to 2^63 − 1 (`privacy_core NOTE_VALUE_BITS = 63`, inside
`note_cm` and `stake_cm`): an action's spend and output value, a stake
proof's input and output amounts and a vote's note amounts are each at most
2^63 − 1, so no proof can create a note a wallet ignores; x/shielded's
MaxNoteValue is the same. A witness above it fails `nargo execute`. Public
amounts (`v_in`, `v_out`, a bundle's balance) are not notes and stay u64.

**[wallet]** Both apps parse public amounts as unsigned decimal u64 (no
sign, ASCII digits only) and take only values up to 2^63 − 1: a row,
decrypted note or stake note above that is ignored (never wrapped). Totals
shown to the user saturate; amounts a tx is built from are checked (an
overflow is an error, never a wrong change); derth × rate saturates at
2^63 − 1 (a negative rate is 0).

A note's asset is carried as its id. The wallet resolves ids to denoms from
`uerth`, `uanml` and what it learns (§19); an id it cannot resolve is kept
as `asset/<hex>`, spendable inside the pool.

## 5. Note ciphertexts

Four formats, told apart by length:

| format | bytes | plaintext | used for |
| --- | --- | --- | --- |
| v1 note **[shared]** | 217 | 169 | a bundle's outputs: sends, change, memo records, dummies |
| v2 blind note **[shared]** | 177 | 129 | every pool note the chain mints |
| out_ciphertext **[shared]** | 80 | 64 | outgoing recovery payload (`recipient_ek_pub \|\| esk`, key = HKDF-SHA256(`ovk`, salt `"earth.out.v1"`, info `cm \|\| cv \|\| epk`)) |
| wallet stake note v2 **[wallet]** (length pinned by the chain) | 201 | 153 | every stake note |

The AEAD is ChaCha20-Poly1305 with a zero 12-byte nonce and empty aad; esk
is fresh per note, so the nonce never repeats under a key. A shared secret
of all zeros (low-order epk) is refused.

**v1 note.**

    ct  = epk (32) || ChaCha20-Poly1305(key, pt)                                   217 bytes
    key = HKDF-SHA256(ikm = X25519(esk, ek_pub), salt = "earth.note.v1", info = epk || cm)
    pt  = 0x01 || asset_id (32) || value (u64 BE) || rho (32) || rcm (32) || memo (64, zero padded)   169 bytes

The recipient decrypts with the note's public cm and accepts only if
`H(TAG_CM, asset_id, value, H(TAG_PC, owner_pk, rho, rcm)) == cm`. Memo
trailing zeros are dropped on read. A dummy output is a value-0 uerth note
encrypted to a throwaway key. Golden: esk = 01 02 … 20, note (uanml,
1000000, rho = Poseidon2([7]), rcm = Poseidon2([8]), memo "memo") to the
address of §3:

    07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c27a4ccf6eb32e22c660248ac5cfc37d11c
    e870fdb324e97e1e94176876b187056319e704577b33ba5fa53a834ac83f419c51cbea350859acf194fd7c69dc74074d50
    3714b4783349656cd5427e678cfec273deb29a786db6ca40b1b95cf5a5356bab620aa7657442f8d130c415aa7c9bfdbc70
    094c927ecc8448cd159c76fb0d937b4af129915b6eee36c1066dfd4e66ccbd1fa244c0ce319a0cc12095a58d894477a819
    4318471c9d1365d3eb99e330944de6893064b50614

(cm = 05e80ddba92b607efc03967707d42b7cbc814f5767040a9066902fb53b3ff5a3)

**v2 blind note (chain `EncryptBlindNote`).** Required, exactly 177 bytes,
on every note the chain mints to a hidden owner: MsgShield (the gas grant
included), MsgRegister (ciphertext_anml and ciphertext_erth, both v2),
MsgClaimAnml, MsgBuyAnml, MsgNoteSwap, MsgAddLiquidityShielded (share;
refund: one ciphertext for both refund notes, same pc),
MsgRemoveLiquidityShielded (both legs), MsgRemoveLiquidity (ANML leg),
MsgUndelegate (the payout), MsgExecuteContractPrivate (automatic shielded
refund on revert), and `pc_gas` of `/gas/register`.

    ct  = epk (32) || ChaCha20-Poly1305(key, pt)                                   177 bytes
    key = HKDF-SHA256(ikm = X25519(esk, ek_pub), salt "earth.note.v2", info = epk)
    pt  = 0x02 || rho (32) || rcm (32) || memo (64, zero padded)                   129 bytes

info cannot bind cm (the sender does not know the value), so the binding is
the recipient's check: it opens ct and accepts only if `CM(AssetID(denom),
value, PC(owner_pk, rho, rcm)) == cm` with the denom and value the chain
published for that position (the indexer's note row `amount`,
`<n><denom>`). The wallet uses fresh random rho, rcm and esk for each and
an empty memo for its own. Golden (chain formats_test.go goldenKeys: ek =
01..20, esk = 40..5f, owner_pk = OwnerPK(7), rho 11, rcm 13, memo "golden
memo"; vectors `blind.note_ct`), pinned in `BlindNoteTest`:

    79a631eede1bf9c98f12032cdeadd0e7a079398fc786b88cc846ec89af85a51a8b8d4fe44e9fcb771cba93975cb4507ff1d20e44
    6a6a4cd8336f9a50186a7de58a5b4570c62bfd9cd347f5921103700103da6af3ce492bbd1f936a4310b3b01a1d583847125f76
    32547dfb2ea23c438f21cd4a419f9ef66d92660af42686e93c890bc37f68cf282f46ca2550ab2df0ce7191a11e7721ce736e0d
    1bdd62af8be221017ee455ab79e7b2ea0e756a86c39910

A split payout (§12, x/dex MintNoteSplit, an undelegation payout) mints
several notes with the same pc and ciphertext, each its own amount and
position: each row decrypts to the same (rho, rcm) and its own amount gives
its cm; the wallet never dedupes by ciphertext, pc or opening.

**Wallet stake note v2 ("earth stake note v2"; the chain pins only its
length, WalletStakeCiphertextBytes = 201).** For every stake note (each is a
stake proof's output), always to the wallet's own address:

    ct  = epk (32) || ChaCha20-Poly1305(key, pt)                                   201 bytes
    key = HKDF-SHA256(ikm = X25519(esk, ek_pub), salt "earth.stake.v2", info = epk || cm)
    pt  = 0x04 || asset_id (32) || amount (u64 BE) || rho (32) || rcm (32)
          || move_key (32) || move_time (u64 BE) || exposed (u64 BE)              153 bytes

Accepted only if `H(TAG_STAKE, asset_id, amount, H(TAG_SPC, owner_pk, rho,
rcm), label) == cm` (§7). The three label fields are all zero for an
unlabelled note (label 0; same length, so the ciphertext does not tell);
otherwise move_key ≠ 0, move_time ≠ 0 and 0 < exposed ≤ amount, else the
note is refused. Golden (esk = 40..5f, the v2 golden keys, asset
AssetID(vectors `derth_denom`), amount 1,800,000, rho 11, rcm 13), pinned
in `BlindNoteTest` on both platforms:

    unlabelled (cm vectors blind.stake_cm_derth_1800000):
    79a631eede1bf9c98f12032cdeadd0e7a079398fc786b88cc846ec89af85a51a4acda0bd0608c8007ac2122efac709dab693cd96e83cab5ab4603f747f3c136214b4f26db58f5c9a523c7936ed9eded5dcca94061e0f2cde9565e931dbbcde137eb70d7626ff5a5f7f87ca16bf918c833c0e751a006159e638180e36d8c9390721e533f265d6c082c3b39282802bdef58ce478ee525812f7a2409ea2d7582e980be9bd239897e0a849e9bb197f09bdd3bd37309625b149d5c16b7a883c2e3573786ab371c01d82e218
    labelled move_key 0x4d4b, move_time 1000, exposed 200 (cm blind.stake_cm_derth_1800000_labelled):
    79a631eede1bf9c98f12032cdeadd0e7a079398fc786b88cc846ec89af85a51a524088d6a8c8bfb2c4c18834e3dca9e08f49563fb5d05b22c0fa65732779254918403cfc2bb8d36aa9c8839639732209620e6666fa89c49fcda050c3d5d4324a3e316bcad126dba984ba60ca4edde3f2e3e4dd565e9d4bd8b85195072085bef5f2454561786101b50164958e27585a23ebbbafff57047de9813082e6a96f0034a597ea4639cad38084f5cf40e3808eee9eb85a4eb63fef8621553805d590d6d5101e93f8be0b7e60e3

The stake ciphertext has no memo.

**Open notes [chain].** A note the chain mints with an opening it chose
(only the referral note, §13) has no ciphertext: its notes-stream row
carries `owner_pk`, `rho` and `rcm` instead, and it is ours iff owner_pk is
our own and `H(TAG_CM, AssetID(denom), amount, H(TAG_PC, owner_pk, rho,
rcm))` is the row's cm. It is spent like any other note (nf needs nk; the
published opening links nothing without it).

## 6. Memo records (value-0 pool notes)

**[wallet]** Restoring from the mnemonic must recover state no chain query
names. The wallet records it in value-0 uerth pool notes to the wallet's
own address (v1 ciphertext, 217 bytes), carried as outputs of a fee bundle,
whose 64-byte memo is a record. Every record is tagged so only the holder
of nk can make one (anyone can send this wallet a value-0 note with any
memo); the tag is the first 16 bytes of a field element's 32-byte BE form,
and is compared before anything else is done with the record. Sync opens
every pool note anyway; a value-0 note is read for its record, then
dropped.

**Registration record (version 2).** One output of MsgRegister's fee
bundle:

    memo = "ER" (0x45 0x52) || 0x02 || country (2 ASCII bytes A-Z, 0x0000 unknown)
           || built_at (u64 BE unix seconds, the wallet's clock when the bundle was laid out)
           || dsc_key (32 BE) || tag (16) || zero padding (3)                   (61 bytes used)
    tag  = first 16 bytes of BE32( H(Tag("earth.rectag"), nk, dsc_key, U64(built_at)) )                 (generation 0)
           first 16 bytes of BE32( H(Tag("earth.rectag"), nk, dsc_key, U64(built_at), U64(g)) )         (generation g >= 1, §2)

The tag names the identity generation the registration proved with: a
reader tries generations 0 to the highest it knows (§13) plus 8, and the
first whose tag recomputes is the record's. Generation 0's record is byte
for byte the record above.

A memo is a record only if the magic and version match, the country is
0x0000 or two A-Z letters, dsc_key is canonical, the padding is zero and the
tag recomputes. Version 1 records (untagged) are ignored: such a
registration cannot be restored from the mnemonic (register again).
`country` is the wallet's guess at the verifying CSCA's ISO alpha-2: the
DSC's issuer C= (unknown when unparsable). Sync keeps the 32 newest tagged
records (value 0, never spent). Golden (mnemonic `abandon ×11 about`,
dsc_key = 77, country "FR", built_at = 1790000000), pinned in
`RestoreTest` and `RestoreTests`:

    4552024652000000006ab13b8000000000000000000000000000000000000000000000000000000000000000
    4d1d3756b83dfd918fa510770bc257079b000000
    (tag 1d3756b83dfd918fa510770bc257079b)

**State records (handle and caretaker split).** A handle and a caretaker
split are held by a scope nullifier no query names. Every MsgBindHandle
(claim, renew, change, release), MsgSetCaretaker (cast, refresh, clear),
MsgMoveHandle and MsgMoveCaretaker carries state records:

    handle:    "EH" (0x45 0x48) || 0x01 || kind (u8)
               || handle (32 ASCII bytes, zero padded; zero unless kind 1)
               || zero (12) || tag (16)
    caretaker: "EC" (0x45 0x43) || 0x01 || kind (u8)
               || expires_at (u32 BE unix seconds; 0 unless kind 1)
               || split (40 bytes: (option_id uvarint LEB128, percent u8)…,
                  options ascending, zero padded) || tag (16)
    kind:      1 holds, 2 released / cleared, 3 moved out;
               caretaker 0x81: holds, the split not recorded (it did not fit
               40 bytes, or has more than 20 options), split bytes zero
    tag:       first 16 bytes of BE32( H(Tag("earth.statetag"), nk, Bytes(memo[0..48))) )          (generation 0)
               first 16 bytes of BE32( H(Tag("earth.statetag"), nk, Bytes(memo[0..48)), U64(g)) )  (generation g >= 1)

As with the registration record, the tag names the generation the record is
about (tried 0 to the highest known plus 8, the lookahead N of §19): each
generation holds its own handle and split.

The tag sits at memo[48..64) and covers every byte before it. A record is
accepted only if the magic, version and kind are known, the tag recomputes
(checked first), every padding byte is zero, a held handle is a valid
handle (§14), a kind-1 caretaker record has expires_at ≠ 0, and a recorded
split has 1-20 distinct options of 1-100 percent summing to 100. A written
expires_at is clamped to [1, 2^32 − 1]. Goldens are pinned in `RestoreTest`
and `RestoreTests` (`stateRecordsRoundTripAndRefuseForgeries`). Who writes what:

| tx | to this identity's address | to the new identity's address |
| --- | --- | --- |
| MsgBindHandle claim/renew/change | holds handle | |
| MsgBindHandle release | released | |
| MsgSetCaretaker | holds (split, now + R as estimated when built) / cleared | |
| MsgMoveHandle | moved out | holds handle (tagged with the new nk) |
| MsgMoveCaretaker | moved out | holds (split, the chain's expiry) |

The mover has the new wallet's keys on the phone, so it addresses and tags
that wallet's record (with the new identity's generation). A move within one
wallet, from an earlier generation to the current one (§14), writes both
records to the same address, each tagged with its own generation. How sync
applies them: §19.

## 7. Stake notes, labels, Groundworks tags

**[chain]** Delegated stake lives in its own append-only tree,
owner-locked: it can be merged, undelegated, redelegated, checked in or
voted by its owner, never sent. Its asset names the validator and the
stake's vintage (§15): `derth/<valoper>` for the base vintage (the genesis
month), `derth/<valoper>/<YYYYMM>` for every subsequent month.

    spc   = H(TAG_SPC, owner_pk, rho, rcm)
    cm    = H(TAG_STAKE, AssetID(derth denom), amount, spc, label)
    label = H(Tag("earth.slabel"), move_key, move_time, exposed)    (0: unlabelled)
    nf    = H(TAG_SNF, nk, rho, position)                            position a u32
    gw    = H(Tag("earth.gw"), nk, rho)                              Groundworks tag

The chain mints no stake note: every one is a stake proof's output. A label
marks derth that arrived by a move (§15): `exposed` of it (the move's
credit), `move_key` the move's credit nullifier, `move_time` the time the
move named. It stays until the label window (`window_seconds`,
Query/DebtTree) after move_time has passed; a slash of the source in that
window owes through the move's debt row (§8). A note holds at most one
label. Vectors: `derive.stake_label`, `stake_cm`, `stake_cm_labelled`.

**One note per validator and vintage [wallet].** Every delegation and
credit merges into the wallet's note of the validator's current vintage,
so a wallet holds one note per (validator, vintage); a second of one
vintage appears only beside a labelled note (a move into a validator where
ours is labelled) or from another device, and merges by MsgRestake on the
user's tap (at most one of the two labelled). Notes of different vintages
never merge (different assets); a check-in moves an older one into the
current month.

**Groundworks tags [chain].** A note's Groundworks vote is stored by the
chain under its tag `gw` (no tree position needed: the tag exists before the
note is appended). Every stake proof publishes each input's tag (a padding
input its own, from its padding rho) and the chain cancels the vote stored
under it; an output that votes publishes its own tag and its unexposed
amount (§9, §15). Exposed (labelled) derth in a voting output votes
pending: the chain stores it on the vote (`pending`, `pending_key` = the
move key, `pending_move_time`, `matures_at` = move_time + label window + 1)
uncounted, and in BeginBlock once the window has closed adds min(pending,
the move's debt row retained) (all of it if never slashed) to the vote's
derth (event action `matured`). No re-vote is needed; such a vote names
its move, which the move tx already made public. A note's tag is public once it votes or is spent; a
non-voter's tags appear only at its spends and link nothing. Vectors
`derive.stake_gw` (the derive section's nk and rho), `stake_gw_1_2` (nk 1, rho 2), `tags.gw`.

A vote's weight is shown as derth × its validator's epoch rate (0 when a
Groundworks reset made it stale), as the chain fills `weight` in.

## 8. Trees

All are depth-32 Poseidon2 Merkle trees (**[chain]** `zk/merkle`):

    node = H(left, right)    empty leaf = 0    zero[i+1] = H(zero[i], zero[i])
    bit i of the index = 1  ⇔  the running node is the right child at level i

zero[32] = `0b59baa35b9dc267744f0ccb4e3b0255c1fc512460d91130c6bc19fb2668568d`.

- **Note tree** (x/shielded, append-only): pool note cms.
- **Identity tree** (x/personhood, updatable: a switched or removed leaf is
  zeroed):

      leaf = H(TAG_LEAF, idc, dsc_key, country, activated_at, predecessor_at)

  activated_at is the registration block's time; predecessor_at the time of
  the switch or re-entry that made the leaf (its activated_at), 0 for a
  passport never registered before. Vectors `derive.leaf`, `leaf_pred`.

  **Succession leaves** share the tree: when a passport whose last
  registration (live or lapsed) was to idc_old registers to idc_new ≠ idc_old
  (a switch, or a re-entry), the chain appends, right after the new identity
  leaf,

      succession = H(TAG_SUCC, idc_old, idc_new)      TAG_SUCC = Tag("earth.succ")

  It is never zeroed. The wallet takes it from the indexer's stream like any
  other leaf (no membership proof can use it: another tag and arity). The
  move circuit proves a move along one (§9, §14).
- **Stake tree** (x/shieldedstaking, append-only): stake note cms.
- **Stake nullifier tree** (`zk/indexed`): an indexed (sorted) tree; leaf i
  = H(TAG_SNFL, value, next_value, next_index), leaf 0 the sentinel (value
  0), each leaf pointing at the next larger value (0, 0 for the largest).
  The tree after n inserts is fixed by the final sorted order, so the
  wallet writes the final leaves in one batch (the same root as replaying
  the inserts). nf_size counts leaves, sentinel included. Vectors `indexed`.
- **Slash debt tree** (`zk/debt`): an indexed tree with one row per slashed
  redelegation; leaf i = H(TAG_DEBTL, key, next_key, next_index, retained),
  leaf 0 the sentinel (0, smallest key, its index, 0); the empty tree is
  the sentinel alone (root `0cea3d3e26cd2710109d7cbff5bf48570ba54332f812d538893f0958007f6903`).
  A move with a row is worth its row's `retained`; a move absent (a low
  leaf below it whose successor is above it, or none) is worth its whole
  exposure. Vectors `debt`.

The wallet builds the note, identity and stake trees from the indexer's full
streams and takes its own paths locally: nothing it asks names a leaf of its
own. The nullifier and debt trees are read whole when needed (§15) and
checked against the chain's root.

## 9. Circuits: public-input order and witnesses

**[chain]** Every privacy circuit is proven with the bundled 2^15 + 1 point
SRS (circuit sizes 2^13 to 2^15) and compiled with nargo 1.0.0-beta.22; `bb write_vk` of
every bundled circuit equals the chain genesis's verifying key. Every proof
is exactly 14,656 bytes. Prover kinds split these public-input counts:
action 8, stake 27, membership 8, vote 11, move 5, claim 17.

**action** (one spend and one output of a bundle):

    private: ak_x, ak_y, alpha, nk, s_asset, s_value, s_rho, s_rcm, s_pos, s_path[32], o_asset, o_value, o_pc, rcv
    public:  anchor, nf, cm_out, cv_x, cv_y, rk_x, rk_y, sighash

Spend: `owner_pk = H(TAG_OWNER, ak_x, ak_y, nk)`, `rk = ak + alpha·G_SPEND`,
cm = H(TAG_CM, s_asset, s_value, H(TAG_PC, owner_pk, s_rho, s_rcm))
at s_pos under anchor (not enforced for a dummy, s_value = 0), nf =
H(TAG_NF, nk, s_rho, s_pos). Output: cm_out = H(TAG_CM, o_asset, o_value,
o_pc). cv = s_value·G(s_asset) − o_value·G(o_asset) + rcv·R (§10).

**stake** (one owner-locked operation; ORCHARD_DESIGN 4.1, 8.2):

    private: ak_x, ak_y, alpha, nk, in_amount[2], in_rho[2], in_rcm[2], in_pos[2], in_path[2][32],
             in_move_key[2], in_move_time[2], in_exposed[2],
             out_amount, out_rho, out_rcm, clear,
             debt_low_key, debt_low_next_key, debt_low_next_index, debt_low_retained, debt_low_index, debt_low_path[32],
             cr_in_amount, cr_in_rho, cr_in_rcm, cr_in_pos, cr_in_path[32], cr_out_rho, cr_out_rcm
    public:  anchor, asset, nf_0, nf_1, cm_out, v_in, v_out, clear_before, debt_root,
             cr_asset, cr_nf, cr_cm, cr_v_in, cr_move_time,
             gw_0, gw_1, cr_gw, gw_out, w_out, cr_gw_out, cr_w_out, p_key, p_time, p_ex, rk_x, rk_y, sighash

Two lanes under `anchor`. Lane A (`asset`) spends up to two notes, at most
one labelled, and creates one; v_in is credited (delegation), v_out
leaves (undelegation, a move's source). It either keeps the label
(the output carries the same label, and in_0 + in_1 − exposed + v_in = out
− exposed + v_out) or clears it once `move_time < clear_before`, reading the
move's row in the debt tree at `debt_root` (in_0 + in_1 − exposed +
retained + v_in = out + v_out, output unlabelled). Lane B (`cr_asset`, the
credit lane) merges `cr_v_in` credited by a move into at most one
unlabelled note: cr_in + cr_v_in = cr_out, the output labelled (move_key =
cr_nf, move_time = cr_move_time, exposed = cr_v_in). Padding: an input of
amount 0 publishes 0 or its own would-be nullifier; an output of amount 0
publishes 0 or a zero note's commitment.

Groundworks lanes: each input publishes its tag `gw = H(TAG_GW, nk, rho)`
(gw_0, gw_1 for lane A, cr_gw for lane B; a padding input 0 or its own).
Each output either votes, publishing its own tag and its unexposed amount
(gw_out = H(TAG_GW, nk, out_rho), w_out = out − exposed;
cr_gw_out = H(TAG_GW, nk, cr_out_rho), cr_w_out = cr_in when the credit is
labelled, else cr_out), or publishes 0 and 0. An output of amount 0 cannot
vote. A voting output's exposure votes **pending**: lane A, when it votes
and keeps a label, publishes (p_key, p_time, p_ex) = the label's (move_key,
move_time, exposed), else all three 0; the credit lane's pending part is
the credit itself (cr_nf, cr_move_time, cr_v_in), so a credit into a
validator with no note votes with cr_w_out = 0 and its tag. The chain adds
the pending part by itself once the move's window closes (§7). Vectors `public_inputs.delegate`, `undelegate`,
`redelegate`, `redelegate_vote`.

**Stake padding [chain, ORCHARD_DESIGN 8.3].** Every stake msg
(Delegate, Undelegate, Redelegate, Restake) spends in both lane-A slots:
nf_0 and nf_1 are both non-zero, and so are gw_0 and gw_1 (a padding slot
publishes its own tag), else the chain refuses the proof's shape. A
redelegation's lane B publishes cr_nf and cr_gw likewise. A slot holding none of the wallet's notes is a padding
input (amount 0, a fresh random rho and rcm, pos 0, path zero) publishing
its own would-be nullifier H(TAG_SNF, nk, rho, 0), so a merge of two notes
looks like a spend of one (a zero nf_1 used to show a single spend, and a
second note at a validator mostly sits beside a labelled redelegation
credit).

**vote** (MAX_NOTES = 2 stake notes of one validator on one proposal,
nothing spent; ORCHARD_DESIGN 4.2, 8.5):

    private: ak_x, ak_y, alpha, nk, amount[2], rho[2], rcm[2], pos[2], path[2][32],
             move_key[2], move_time[2], exposed[2],
             low_value[2], low_next_value[2], low_next_index[2], low_index[2], low_path[2][32],
             debt_low_key[2], debt_low_next_key[2], debt_low_next_index[2], debt_low_retained[2],
             debt_low_index[2], debt_low_path[2][32]
    public:  note_root, nf_root, debt_root, asset, weight, proposal_id, vnf[0], vnf[1], rk_x, rk_y, sighash

For each used slot (amount ≠ 0): the note is under note_root (the
snapshot's stake root); its spend nullifier H(TAG_SNF, nk, rho, pos) is not
in the nullifier tree at nf_root (a low leaf with low.value < nf <
low.next_value, or low.next_value = 0); vnf = H(TAG_VNF, nk, rho, pos,
proposal_id); its value is its amount, or for a labelled note amount −
exposed + retained against the current `debt_root`. An unused slot (amount
0, rho = r, every other field zero) publishes the padding nullifier
vnf = H(TAG_VPAD, nk, r, proposal_id), r fresh random per vote: it looks
like a note's vnf and never equals one (tag and arity differ), so the
number of notes voted is hidden. 0 < weight ≤ the sum of the values. Vector `public_inputs.stake_vote`.

**membership** (anonymous proof of a live registration):

    private: id_secret, dsc_key, country, activated_at, predecessor_at, leaf_index, siblings[32]
    public:  root, scope, nullifier, signal, excluded_dsc, excluded_country, max_activation, max_predecessor

Proves the leaf is in the identity tree at root, nullifier = H(TAG_SN,
id_secret, scope), dsc_key ≠ excluded_dsc, country ≠ excluded_country
unless that is 0, activated_at ≤ max_activation, predecessor_at ≤
max_predecessor, and binds signal (the msg's sighash). "No bound" is 2^63 −
1 (`Privacy.NO_BOUND`). Vector `membership_public_inputs`.

**move** (a handle or caretaker split passes to the same passport's next
identity; MsgMoveHandle, MsgMoveCaretaker):

    private: old_secret, new_secret, succession_index (u32), succession_siblings[32],
             dsc_key, country, activated_at (u64), predecessor_at (u64),
             leaf_index (u32), siblings[32]
    public:  root, scope, old_nullifier, new_nullifier, signal

Proves H(TAG_SUCC, H(TAG_ID, old_secret), H(TAG_ID, new_secret)) is in the
identity tree at root (at succession_index), the successor's identity leaf
H(TAG_LEAF, H(TAG_ID, new_secret), dsc_key, country, activated_at,
predecessor_at) is too (at leaf_index; the successor's own registration
record gives those fields), old_nullifier = H(TAG_SN, old_secret, scope),
new_nullifier = H(TAG_SN, new_secret, scope), and binds signal (the msg's
sighash). scope is Scope("handle") for MsgMoveHandle and Scope("caretaker")
for MsgMoveCaretaker; root is a recent identity root (as a membership's).
The prover needs both identity secrets: the old wallet's and the new
wallet's, both on the phone. 8,362 gates (2^14). Bundled as
`assets/circuits/move.json` (Android and iOS share the folder);
`bb write_vk` of it equals the chain genesis's `move` key. The engine sets
the msg's MoveProof (root, both nullifiers, proof) once proven; a quote lays
out random nullifiers, as for a membership. `fixture_move` (test resources)
is a wallet witness of a post-switch handle move: nargo executes it, bb and
Swoirenberg prove it, and the chain's verifier (tools/chainverify) accepts
the proof under the genesis key.

**claim** (multi-day ANML claim run, up to 7 days in one proof; MsgClaimAnmlDays):

    private: id_secret, dsc_key, country, activated_at, predecessor_at, leaf_index, siblings[32]
    public:  root, scopes[7], nullifiers[7], signal, max_activation

Proves one live identity leaf under `root` satisfies `activated_at ≤ max_activation`,
computes `nullifiers[i] = H(TAG_SN, id_secret, scopes[i])` for each non-zero scope
(trailing unused slots 0 in both `scopes` and `nullifiers`), and binds `signal` (the
msg's sighash). 17 public inputs. Bundled as `assets/circuits/claim.json`.

**passport** (`lean_poa_*`, 33 variants; registration only): one circuit per
DSC key type (RSA-2048/3072/4096; ECDSA P-224/256/384/521, brainpoolP224r1/
256r1/384r1/512r1), signature padding (PKCS#1 v1.5, PSS) and hash profile
(data-group hash, eContent hash, signature hash), listed in
`circuits/variants.json` and bundled as
`assets/circuits/passport_variants.json` (PASSPORT_COVERAGE.md). Every
variant has the same public inputs `current_date` (u32 YYMMDD), `address`
(the registration binding, §13), then the returned `nullifier`, `dsc_key`
commitment and `idc`. The wallet sends them as MsgRegister.public_signals,
decimal, in that order: [current_date, address, nullifier, dsc_key, idc].
`idc` = H(TAG_ID, id_secret) is computed in the circuit from the private
witness `id_secret`; the chain (params.idc_index = 4) requires it to equal
MsgRegister.idc, so a passport is registered only to an identity whose
secret its prover holds.
`signature_algorithm` is the variant id.

**Proof date [chain + wallet].** The wallet always proves on today's UTC
date. The chain accepts current_date within current_date_max_skew_seconds
(48 h) of the block time and records it as Registration.proof_date (field
9, unix seconds at midnight UTC). A switch (the passport live under another
idc) must be proven on a strictly later date than the live registration's
proof_date, else error 1128 (ErrSwitchProofStale): a passport switches at
most once per UTC day, and the wallet says so ("try again tomorrow"). The
check is in the ante, so a refused switch costs nothing.

**Keeping a sent registration's identity [wallet].** A registration's bytes
are public once broadcast, and one that failed or was refused may still
land while its current_date is within the skew. From just before the
broadcast the wallet records `registration_keep_until` (iOS
`registrationKeepUntil`) = current_date (unix) + the skew in the wallet's
state, the skew being the chain's current_date_max_skew_seconds (x/personhood
params, field 7, read from `/earth/personhood/v1/params` before the
broadcast) taken in [172,800, 366 days]: never below the default 48 h (a
node that says nothing, or 0, gets 48 h; a shorter window would only mean
keeping longer than needed), never above the year governance may set plus a
day; until then that wallet counts as possibly registered (a switch
target's "already has a registration" warning), and its identity, so its
recovery phrase, must be kept. A reset or genesis switch of the synced
data carries it.

**Variant selection [wallet].** From EF.SOD: the LDS security object's
hashAlgorithm (H_dg), SignerInfo digestAlgorithm (H_ec), signatureAlgorithm
(PKCS#1: `shaXWithRSAEncryption`, or `rsaEncryption` with H_ec; PSS:
`RSASSA-PSS` params, RFC 4055 defaults; ECDSA: `ecdsa-with-SHAx`, or
`id-ecPublicKey` with H_ec) and the DSC key (RSA bit length and exponent;
the curve by named OID, or by explicit ECParameters matching p, a, b, G, n
and cofactor 1). The id is `lean_poa_<key>[_pss]_<hash>` when the three
hashes agree, else `lean_poa_<key>[_pss]_<H_dg>_<H_ec>_<H_sig>`. Refused as
unsupported, with the scheme named ("This passport's signature type isn't
supported yet (RSA-2048 PSS, SHA-1)"): a DG1 that is not 93 bytes, absent
signed attributes, an unknown hash, curve, key or signature OID, an MGF1
hash other than the message hash, a trailer other than 1, a PSS salt over
64, an RSA exponent that is even or outside [3, 2^17), no variant for the
combination, or an eContent or signed-attributes encoding longer than the
variant's maximum (by H_dg: SHA-1 439, SHA-224/256 695, SHA-384/512 751
bytes; by H_sig: 247, 256, 239). The scheme strings and every rule are
`circuits/tools/passportgen/reference.py`'s; the shared fixtures
`circuits/fixtures/<variant>` and `fixtures/unsupported/*` hold its output,
which both apps reproduce byte for byte (Android PassportInputsTest, iOS
PassportInputsTests and corecheck).

**Witness.** dg1 (95, zero-padded), dg1_len, e_content and signed_attrs
zero-padded to the variant's maxima with their lengths, dg1_hash_offset and
econtent_hash_offset (the index of the digest right after its DER prefix:
`30 (H+5) 02 01 01 04 H` and `06 09 2A864886F70D010904 31 (H+2) 04 H`),
`id_secret` (the identity's secret, "0x" hex: the one whose idc
MsgRegister names), current_date, address, then by key: RSA `dsc_modulus`, `dsc_redc`
(floor(2^(2·bits+6) / n)), `sod_signature` as 120-bit little-endian limbs
(18, 26, 35), `dsc_exponent`, and for PSS `pss_salt_len`; P-256
`dsc_pubkey_x`, `dsc_pubkey_y`, `sod_signature` r‖s (low s); other curves
the coordinates and `sod_signature_r`, `sod_signature_s` (low s), each at
the curve's coordinate width. Bytes as "0x%02x" strings, scalars and limbs
as "0x" lowercase hex.

**Circuits.** The 16 variants of the 2^18 tier ship in the app (stripped to
bytecode and ABI); the other 17 are fetched once, on demand, from
`download_base` + `<id>.json.gz` (the backend's `/circuits`), inflated, and
kept only if the JSON hashes to the variant's pinned `sha256`.

**SRS.** Both apps bundle the first 32,769 G1 points of Aztec's bn254
transcript (`crs.aztec.network/g1.dat` bytes 0..2,097,215, file
`srs/bn254_g1_32769.dat`, sha256
`d769ac6c98f8fab858a7e9967f2b7f181d8ad9fdcdf55438c915696febf0e99c`), checked
before use and passed to bb as a `.dat` path: proving a private tx never
touches the network, and a missing file is an error (never a download). The
passport circuits' SRS (too large to bundle) comes in three tiers, each a
byte range of the same file, hash-pinned in the manifest: 2^18 + 1 points
(`8f5cd75519c2e995fa47aa7ecd7b213b9ae13824bc4b0f15025a63acd8c139eb`, fetched
at launch), 2^19 + 1
(`1df37a2ce1da3713c7300691a65ffe84de144ea64899d5cfbf0061aaaeb6ad31`) and
2^20 + 1 (`0f238856e55722f15a4d64ef0de12b4260e218245590bd3a6c900aee188de8e5`),
fetched before proving a variant of that tier; streamed to a staged file,
hashed as it comes, cut off at the range's length, no redirect followed,
kept out of backups. A larger tier's file serves a smaller circuit. iOS
reserves the passport size for a private proof only from a local file (the
largest bundled circuit, the 2^18 tier).

**Witness dumps.** With `PRIVACY_TOML_OUT=<dir>` the wallet tests write every
witness as `<dir>/{action,stake,membership,vote}/<test>_<i>/Prover.toml`
(§21).

## 10. Bundles

**[chain]** (zk/orchard, ORCHARD_DESIGN 2.3-2.5). A bundle is N ≥ 2 actions,
each proven on its own, a public value balance per denom, and a binding
signature.

- **Value commitments** on Grumpkin (Noir's embedded curve, y² = x³ − 17):

      G_a = hash_to_point(TAG_GEN, AssetID(denom))
      R   = hash_to_point(TAG_CV_R, 0)
      hash_to_point(tag, input): x = H(tag, input, ctr), least ctr with x³ − 17 a square, y its root ≤ (p − 1)/2
      cv  = v_spend·G_spend − v_out·G_out + rcv·R

  R is pinned (`privacy_core::value::R`, ctr 0; vectors `orchard.r`). A
  point on the wire is x (32) || y (32).
- **Digest:**

      digest = H(TAG_BUNDLE, U64(N), [anchor_i, nf_i, cm_i, cv_x_i, cv_y_i, rk_x_i, rk_y_i, Bytes(ct_i), Bytes(out_ct_i)]…, U64(M), [AssetID(denom_j), U64(amount_j)]…)

- **Spend-authorization signature** (per action, Schnorr over Grumpkin, base `G_SPEND`; 96 bytes):

      rk  = ak + alpha·G_SPEND             rsk = (ask + alpha) mod n
      k   = SHA-512("earth.sasig.nonce" || BE32(rsk) || sighash || rnd (32 fresh random bytes)) mod n
      Rn  = k·G_SPEND
      e   = H(TAG_SASIG, Rn.x, Rn.y, rk.x, rk.y, sighash)
      s   = k + e·rsk mod n
      sig = Rn.x || Rn.y || s

  Verify: `s·G_SPEND = Rn + e·rk`, `Rn` and `rk` on the curve and not infinity, `s < n`.
  `StakeProof` and `MsgStakeVote` carry the same `(rk, spend_auth_sig)` pair over the msg's sighash.
- **Outgoing ciphertext (`out_ciphertext`, 80 bytes):** every action carries an
  80-byte `out_ciphertext` encrypted under `ovk` (`HKDF-SHA256(ovk, salt="earth.out.v1", info=cm||cv||epk)`),
  carrying `recipient_ek_pub (32) || esk (32)` for real outputs and 80 random bytes for dummies.

- **Binding signature** (Schnorr over Grumpkin, base R; 96 bytes):

      bvk = Σ cv_i − Σ amount_j·G_j        bsk = Σ rcv_i mod n
      k   = SHA-512(BE32(bsk) || sighash || rnd (32 fresh random bytes)) mod n     [wallet: the nonce]
      Rn  = k·R
      e   = H(TAG_BSIG, Rn.x, Rn.y, bvk.x, bvk.y, sighash)
      s   = k + e·bsk mod n
      sig = Rn.x || Rn.y || s

  Verify: s·R = Rn + e·bvk, Rn on the curve and not infinity, s < n, bvk not
  infinity. n is Grumpkin's group order (vectors `orchard.n`).
- **Balances** are computed from the actions (spends − outputs per denom,
  positive only, sorted by denom); a negative one is refused.

**Layout [wallet].** The msg's public release per denom (a fee in uerth, an
unshield, what a module takes) plus every payment output is what must leave
each denom; notes per denom: the smallest single note covering it, else the
fewest notes largest first with the last swapped for the smallest that still
covers. Each denom's surplus returns as one v1 change note to self. Spends
and outputs are shuffled independently and paired into max(#spends,
#outputs, 2) actions (an action's spend and output may be different
assets), dummies filling either side: a dummy spend has value 0, asset
uerth, a fresh random rho and rcm, position 0 and a zero path (its
nullifier is still published and spent); a dummy output value 0, asset
uerth, a random pc and a ciphertext to a throwaway key. Every action's
anchor is the wallet's current chain-verified note root. Every rcv is a
fresh random field element. A layout above x/shielded's
max_actions_per_bundle (chain default 16; zk/orchard MaxActions 32 bounds
it) is refused ("merge first"; the user merges a denom's smallest notes in
one MsgSend to self).

## 11. Private transactions

**Shape [chain].**

- TxRaw with one Any, AuthInfo with no signer infos, fee = exactly the msg's
  private fee in uerth, no payer or granter, no signatures, no
  timeout_timestamp (refused for private txs), AuthInfo.tip unset.
- **Canonical bytes.** The tx is exactly TxRaw{body_bytes, auth_info_bytes},
  each part and the msg inside the body the canonical protobuf encoding of
  what it decodes to (fields in number order, minimal varints, no default
  scalars, no unknown or extension fields). Both apps encode with protobuf
  builders (javalite, SwiftProtobuf), which produce exactly this.
- **Ciphertext and spend-auth slots.** Every action carries a 217-byte
  `ciphertext` (dummies included), a 64-byte `rk`, a 96-byte `spend_auth_sig`,
  and an 80-byte `out_ciphertext`. A `StakeProof` carries exactly two lane-A
  nullifiers and exactly two lane-A groundworks_tags; anchor, commitment,
  credit_nullifier, credit_commitment, debt_root, credit_groundworks_tag,
  vote_tag, credit_vote_tag and pending_key are each 32 bytes; `rk` is 64 bytes
  and `spend_auth_sig` is 96 bytes; `ciphertext` is
  exactly 201 bytes iff `commitment` is non-zero (else empty), likewise
  `credit_ciphertext` and `credit_commitment`; debt_root is zero exactly
  when clear_before is 0; pending_key, pending_time and pending_exposed are
  all set or all zero; lane A's vote tag is non-zero exactly with a positive
  vote weight or a pending exposure; a credit vote weight needs its tag (a
  credit tag with weight 0 votes the credit pending); and the msg's groundworks_split is non-empty
  exactly when an output votes. `MsgStakeVote` likewise carries a 64-byte `rk`
  and 96-byte `spend_auth_sig`. Both apps check the counts, lengths,
  ciphertexts and debt_root rule before broadcast; the chain refuses the
  rest.
- **One use per binding.** A registration's binding is refused once a
  registration with it has landed (§13).
- **gas_limit** at most 5× what the tx uses.
- **Sighash** (every private msg; vectors `binding.sighash_tx`, `msgs`):

      sighash = H(TAG_SIGNAL, Bytes(type_url), Bytes(chain_id), U64(K), digest(bundle_0..K-1),
                  Bytes(memo), U64(timeout_height), U64(gas_limit), msg fields…)

  `Bytes(memo)` over the memo's UTF-8 bytes (Bytes("") for none); 0 for no
  timeout. The msg fields are in §12. Every action proof, the stake proof,
  the vote proof and the membership (as its signal) are made over it, and
  every bundle's binding signature signs it.

**Fee rule [chain].** fee = the bundles' uerth balance less the uerth the
msg moves itself. Moves: MsgDelegate.amount; MsgNoteSwap.amount_in when
denom_in is uerth; MsgAddLiquidityShielded.erth_amount; nothing for every
other staking, dex, personhood and assembly msg (their whole uerth balance
is the fee). MsgSend and MsgExecuteContractPrivate name their `fee` explicitly
(for MsgSend, uerth beyond `fee` is unshielded to its receiver; for
MsgExecuteContractPrivate, balances beyond `fee` are deposited into the
contract's shielded vault `wasm_vault`). No msg pays from its output: a swap
of ANML into ERTH needs an ERTH note for its fee.

**Assembly [wallet]** (`PrivateTxEngine`):

1. timeout_height = the LCD's latest height + 50. The tip must be within
   1,000 blocks of the store's `verified_height` (the indexer height of the
   last verified sync), else the wallet syncs once and retries, then
   refuses (TipOutOfRange).
2. Lay the tx out at a guessed fee (3,000,000 gas) with 14,656-byte
   placeholder proofs and a zero binding signature over the real anchors,
   commitments, value commitments and ciphertexts, and simulate. gas limit
   = simulated gas + max(10 %, 20,000); fee = max(x/shielded min_fee,
   ceil(node min gas price × gas limit)). Re-lay at that fee; if the action
   count changes, simulate again (at most 4 rounds, the fee only rising
   after the first).
3. **Fee cap.** Before anything is proven the fee must be at most min(2 ERTH,
   2 × the wallet's own estimate), the estimate pricing (at the node's gas
   price, at least min_fee) the gas of the tx's shape at the chain's
   default schedule: 100,000 + 10 per tx byte + per bundle 100,000 +
   2,300,000 per action; + 3,650,000 for a stake proof (+ 550,000 for a
   credit lane and 1,024 × 5,000 + 128 × 20,000 for MsgRedelegate's
   x/staking record at its worst); + 2,150,000 for a membership or a move
   proof (+ 3 × 150,000 for MsgMoveHandle, + 5 × 150,000 for
   MsgMoveCaretaker: four and six note writes); + 2,150,000 + N × 150,000 for
   MsgClaimAnmlDays; + 3,300,000 + 6 × 150,000
   for MsgRegister (six note writes, the sixth the succession leaf a switch
   or re-entry appends); + 2,250,000 + (1 + 2) × 150,000 (both slots, padding included) for
   a stake vote; + 8 × 150,000 for MsgBindHandle (a bind is priced as nine
   note writes); + `wasm_gas_limit` + 2 × 150,000 for MsgExecuteContractPrivate. x/shielded's gas prices are capped (proof 10M, note 1M,
   bundle 1M). A node asking more is refused (FeeAboveCap; nothing proven
   or sent).
4. **Confirm sheets.** Every tx comes from a confirm sheet whose fee bounds
   it: a fee above the sheet's throws before proving (FeeAboveQuote) and
   the sheet is shown again at the new fee. A sheet's fee estimate is
   10,000,000 gas for a private tx, 12,500,000 for a handle bind, 13,000,000
   for a registration; these are never declared as a gas limit.
5. **Quotes** (simulate without proving, for a sheet) carry random
   nullifiers in place of the wallet's (pool, stake lane A and credit, the
   membership's, both of a vote's vote nullifiers; other zeros stay zero), so the node learns
   nothing about the notes before the user confirms.
6. Fix memo, timeout_height and gas limit; compute the sighash; prove every
   action, the stake proof, the membership and the vote over it; sign every
   bundle; check every proof is 14,656 bytes, the sighash recomputes, the
   fee is exactly the quote and the slots above; broadcast.

The wallet sets memo "" except on an unshield, which may carry a user memo
(an exchange deposit tag).

**Anchors.** CheckTx/ReCheckTx refuse an anchor lapsing within 120 s of the
last block, and a proposer leaves out a tx whose anchor lapsed by its
block's time. Before laying out a private tx the wallet reads its local
root's record (`/earth/shielded/v1/roots/{root}`: `valid`, `expires_at`, 0
for the latest root); the chain computes `expires_at` as the root's
`superseded_at` (RootRecord field 5: the time of the block whose root
replaced it, 0 while it is the latest) + root_window_seconds, so a root
stays an anchor for the full window after it stops being the latest,
however long it was the latest; `time` (when it was recorded) no longer
bounds it. The stake tree's StakeRoot has the same `superseded_at` (field
5) and window rule; the wallet anchors stake proofs to its synced stake
tree's root, which is the chain's latest or was superseded within the
window. The wallet never computes an expiry from `time`. One lapsing within 1,800 s of the LCD tip's time
makes it sync first (a newer root), and if that is still too old the tx is
refused before anything is proven (Android SyncFirst, iOS AnchorTooOld). A
node that does not say `expires_at` leaves the chain's own check.

**Pending spends [wallet].** The notes (and stake notes) a tx spends are
marked pending before it is sent, with its timeout_height and its hash
(computed locally: uppercase hex SHA-256 of the raw tx bytes; a node naming
another hash is an error). A refusal that proves the tx is in no mempool
(CheckTx's non-zero code, no connection at all) unmarks them at once; any
other failure keeps them. They are released only when the LCD's latest
height is past that timeout_height, the wallet has read the nullifier
stream through it without seeing their nullifiers, and the LCD says the tx
is missing (`GET /cosmos/tx/v1beta1/txs/{hash}` 404) or failed in its block
(code ≠ 0): never by the wall clock. A tx the LCD says is in a block whose
spend the indexer never reported keeps them pending and the sync
unverified; an LCD that cannot say keeps them. A mark (note, stake note,
vote, move) whose timeout_height is more than 1,050 blocks past the current
`verified_height` came from an inflated tip and is settled by the tx's
status alone (missing or failed: released; notes after a 15-minute mempool
grace). Marks from builds without a hash keep the timeout alone, and without
a timeout, 15 minutes.

## 12. Messages

**Per msg [chain]:** type URL, bundle field, fields bound after the
digests (each msg's Go `SighashFields`), and the membership scope / stake
proof it carries. `StakeFields` (every stake-proof msg, first):

    StakeFields = anchor, nf_0, nf_1, cm, Bytes(ciphertext), credit_nf, credit_cm, Bytes(credit_ciphertext),
                  U64(clear_before), debt_root, gw_0, gw_1, credit_gw,
                  vote_tag, U64(vote_weight), credit_vote_tag, U64(credit_vote_weight),
                  pending_key, U64(pending_time), U64(pending_exposed), rk_x, rk_y
                  (absent field: 0; absent bytes: Bytes of nothing)

| msg | sighash fields after the digests |
| --- | --- |
| `/earth.shielded.v1.MsgSend` | Bytes(receiver address bytes, nothing for none), U64(fee) |
| `/earth.shielded.v1.MsgExecuteContractPrivate` | Bytes(contract address bytes), Bytes(msg), U64(wasm_gas_limit), U64(fee), Bytes(refund_pc), Bytes(refund_ciphertext) |
| `/earth.personhood.v1.MsgRegister` | idc, pc_anml, Bytes(ct_anml), pc_erth, Bytes(ct_erth), affiliate, Bytes(signature_algorithm), each public signal as a field |
| `/earth.personhood.v1.MsgClaimAnml` | U64(day), pc, Bytes(ct) |
| `/earth.personhood.v1.MsgClaimAnmlDays` | U64(first_day), U64(day), pc, Bytes(ct), claim.root, U64(len nullifiers), claim.nullifiers… |
| `/earth.personhood.v1.MsgSetCaretaker` | per entry U64(option_id), U64(percent), membership.root, membership.nullifier, U64(max_predecessor) |
| `/earth.personhood.v1.MsgMoveCaretaker` | move.root, move.old_nullifier, move.new_nullifier |
| `/earth.personhood.v1.MsgBindHandle` | Bytes(handle), owner_pk, Bytes(ek_pub) of the address (release: Bytes(""), 0, Bytes("")), membership.root, membership.nullifier, U64(max_predecessor) |
| `/earth.personhood.v1.MsgMoveHandle` | Bytes(handle), move.root, move.old_nullifier, move.new_nullifier |
| `/earth.assembly.v1.MsgVoteProposal` | U64(proposal_id), U64(option), membership.root, membership.nullifier |
| `/earth.assembly.v1.MsgProposeRemoval` | U64(option_id), membership.root, membership.nullifier |
| `/earth.assembly.v1.MsgVoteRemoval` | U64(option_id), U64(option), membership.root, membership.nullifier |
| `/earth.shieldedstaking.v1.MsgDelegate` | StakeFields, Bytes(validator), U64(amount), U64(derth), Bytes(SplitsBytes(groundworks_split)) [, U64(vintage)] |
| `/earth.shieldedstaking.v1.MsgRestake` | StakeFields, Bytes(validator), Bytes(SplitsBytes(groundworks_split)) [, U64(vintage)] |
| `/earth.shieldedstaking.v1.MsgUndelegate` | StakeFields, Bytes(validator), U64(amount), pc, Bytes(ciphertext), Bytes(SplitsBytes(groundworks_split)) [, U64(vintage)] |
| `/earth.shieldedstaking.v1.MsgRedelegate` | StakeFields, Bytes(src_validator), Bytes(dst_validator), U64(amount), U64(dst_derth), U64(move_time), Bytes(SplitsBytes(groundworks_split)) [, U64(vintage)] [, U64(credit_vintage)] |
| `/earth.shieldedstaking.v1.MsgCheckIn` | StakeFields, Bytes(validator), U64(from_vintage), U64(amount), Bytes(SplitsBytes(groundworks_split)) [, U64(credit_vintage)] |
| `/earth.shieldedstaking.v1.MsgStakeVote` | U64(proposal_id), Bytes(validator), Bytes(OptionsBytes), U64(weight), vnf_0, vnf_1, debt_root, rk_x, rk_y (no StakeFields) [, U64(vintage)] |
| `/earth.dex.v1.MsgNoteSwap` | Bytes(denom_in), U64(amount_in), Bytes(denom_out), U64(min_amount_out), pc, Bytes(ct) |
| `/earth.dex.v1.MsgAddLiquidityShielded` | U64(pool_id), Bytes(min_shares), share_pc, Bytes(share_ct), refund_pc, Bytes(refund_ct), U64(erth_amount) |
| `/earth.dex.v1.MsgRemoveLiquidityShielded` | U64(pool_id), erth_pc, Bytes(erth_ct), token_pc, Bytes(token_ct) |

Strings (validator, denom, handle, min_shares, signature_algorithm) are
Bytes of their bytes. Public signals are canonical decimals below p.

- **Vintage fields.** `[, U64(x)]` is appended only when x is
  non-zero, so `vintage` 0 (the base vintage) and the base month spelled out
  never share a sighash. `credit_vintage` needs a non-zero `vintage` on
  MsgRedelegate, so the two never hash alike. The wallet always names both
  (vectors `vintage_vectors.json`: `msgs.*_vintage`, `redelegate_credit`,
  `check_in`, `check_in_credit`).
- **SplitsBytes** = per entry, option_id (u64 BE) || percent (u64 BE)
  (vectors `splits_bytes`); an empty split is no bytes, so a stake msg that
  does not vote binds Bytes(""). Splits are sent sorted by option_id.
- **OptionsBytes** = per option, option (u64 BE) || len (u32 BE) || the
  weight's LegacyDec string (vectors `options_bytes`). Every option weight
  in MsgStakeVote is the canonical LegacyDec string, 18
  decimals ("1.000000000000000000", "0.500000000000000000"; vectors
  `legacy_dec`); the wallet canonicalizes before laying the msg out and
  refuses a weight outside (0, 1].

**Proto field numbers [chain]** (`android/app/src/main/proto/earth/…`;
reserved numbers are never written):

    shielded.Action          anchor 1, nullifier 2, commitment 3, cv 4, ciphertext 5, proof 6,
                             rk 7, spend_auth_sig 8, out_ciphertext 9
    shielded.ValueBalance    denom 1, amount 2
    shielded.Bundle          actions 1, balances 2, binding_sig 3
    MsgShield                sender 1, amount 2, pc 3, ciphertext 4
    MsgSend                  bundle 1, receiver 2, fee 3
    MsgExecuteContractPrivate bundle 1, contract 2, msg 3, wasm_gas_limit 4, fee 5,
                             refund_pc 6, refund_ciphertext 7
    personhood.Membership    proof 1, root 2, nullifier 3
    MsgRegister              fee 1, proof 2, public_signals 3, signature_algorithm 4, dsc_der 5, idc 6,
                             pc_anml 7, ciphertext_anml 8, pc_erth 9, ciphertext_erth 10, affiliate_handle 15;
                             reserved 11-14
    MsgClaimAnml             fee 1, membership 2, day 3, pc 4, ciphertext 5
    ClaimProof               proof 1, root 2, nullifiers 3 (one per day, in day order)
    MsgClaimAnmlDays         fee 1, claim 2, first_day 3, day 4, pc 5, ciphertext 6
    MsgSetCaretaker          fee 1, membership 2, percentages 3, max_predecessor 5; reserved 4
    MsgMoveCaretaker         fee 1, move 2
    MoveProof                proof 1, root 2, old_nullifier 3, new_nullifier 4
    MsgBindHandle            fee 1, membership 2, handle 3, address 4, max_predecessor 6; reserved 5
    MsgMoveHandle            fee 1, move 2, handle 3
    MsgVoteProposal          fee 1, membership 2, proposal_id 3, option 4   (YES 1, NO 2)
    MsgProposeRemoval        fee 1, membership 2, option_id 3
    MsgVoteRemoval           fee 1, membership 2, option_id 3, option 4
    StakeProof               proof 1, anchor 2, nullifiers 3 (two), commitment 9, ciphertext 10,
                             credit_nullifier 11, credit_commitment 12, credit_ciphertext 13,
                             clear_before 14, debt_root 15, groundworks_tags 16 (two),
                             credit_groundworks_tag 17, vote_tag 18, vote_weight 19,
                             credit_vote_tag 20, credit_vote_weight 21, pending_key 22, pending_time 23,
                             pending_exposed 24, rk 25, spend_auth_sig 26; reserved 4-8
    AllocationWeight         option_id 1, percent 2   (groundworks_split entries)
    MsgDelegate              bundle 1, validator 2, stake 4, amount 5, derth 6, groundworks_split 7, vintage 8; reserved 3
    MsgRestake               bundle 1, validator 2, stake 4, groundworks_split 5, vintage 6; reserved 3
    MsgUndelegate            bundle 1, validator 2, amount 3, stake 5, pc 6, ciphertext 7, groundworks_split 8,
                             vintage 9; reserved 4
    MsgRedelegate            bundle 1, src_validator 2, dst_validator 3, amount 4, stake 5, dst_derth 6, move_time 7,
                             groundworks_split 8, vintage 9, credit_vintage 10
    MsgCheckIn               bundle 1, validator 2, from_vintage 3, amount 4, stake 5, groundworks_split 6,
                             credit_vintage 7
    MsgStakeVote             bundle 1, proposal_id 2, validator 3, options 4, weight 5, proof 8,
                             vote_nullifiers 10 (exactly two), debt_root 11, vintage 12,
                             rk 13, spend_auth_sig 14; reserved 6, 7, 9
    MsgNoteSwap              bundle 1, denom_out 2, min_amount_out 3, pc 4, ciphertext 5, denom_in 8, amount_in 9;
                             reserved 6, 7
    MsgAddLiquidityShielded  bundle 1, pool_id 3, min_shares 5, refund_pc 6, refund_ciphertext 7, share_pc 9,
                             share_ciphertext 10, erth_amount 11; reserved 2, 4, 8
    MsgRemoveLiquidityShielded bundle 1, pool_id 2, erth_pc 4, erth_ciphertext 5, token_pc 6, token_ciphertext 7;
                             reserved 3
    MsgAddLiquidity (public) creator 1, pool_id 2, amount_a 3, amount_b 4, min_shares 5
    MsgRemoveLiquidity       creator 1, pool_id 2, shares 3, pc 4, ciphertext 5
    MsgBuyAnml               creator 1, token_in 2, min_amount_out 3, pc 4, ciphertext 5

**Membership statements per msg [chain + wallet].** signal = the sighash;
root = the wallet's verified identity root. Scopes (§1): MsgClaimAnml
`claim(day)`, MsgSetCaretaker / MsgMoveCaretaker `caretaker`,
MsgBindHandle / MsgMoveHandle `handle`, MsgVoteProposal `proposal(id,
round)` (recomputed by the wallet from BallotInputs' `round`; a node's
scope that differs is refused), MsgVoteRemoval `removal(ballot_id)`,
MsgProposeRemoval `propose_removal(option_id, day)` (day = the chain tip
time's UTC day). excluded_dsc and excluded_country are 0 except on ballot
votes, which take them from BallotInputs. Bounds: §14.

**Other rules [chain].**

- An unshield (MsgSend with a receiver) to any module account is refused;
  the wallet refuses it before proving. Module accounts: fee_collector,
  distribution, mint, bonded_tokens_pool, not_bonded_tokens_pool, gov, nft,
  transfer, interchainaccounts, shielded, shieldedstaking, dex, allocation,
  personhood, earth, wasm, wasm_vault, wasm_private_caller; address = SHA-256(name)[:20] (vectors
  `module_accounts`).
- Send-disabled denoms (bank 5, "send transactions are disabled") are
  refused at shield, unshield, a dex note swap (either side), a private
  delegation's ERTH and any module mint into the pool; the wallet explains
  it ("Transfers of this token are switched off on the chain … no
  shielding, unshielding, note swaps or private staking with it"); notes
  already held still move privately.
- derth is owner-locked: never sent or unshielded; LP shares leave the pool
  only by a withdrawal.

## 13. Registration

**Binding [chain].** The passport proof's `address` public input:

    address   = H(TAG_REG, Bytes(chain_id), idc, pc_anml, Bytes(ct_anml), pc_erth, Bytes(ct_erth), affiliate)
    affiliate = 0 for no referrer, else H(Tag("earth.affiliate"), Bytes(affiliate_handle))

The chain id first keeps a registration seen on one network from being
replayed onto another; the circuit takes `address` as opaque. Pinned
(zk/privacy TestRegistrationBindingPinned; vectors `derive.reg_pinned`):
chain_id "earth-1", idc = 1, pc_anml = 2, ct_anml = "anml", pc_erth = 3,
ct_erth = "erth", affiliate = 0 →
`148b3513a501b6ff9c02314f355cb83fb544e22b2a9df79552fe49c944424159`; the
same with "earth-testnet-1" (`derive.reg_testnet`) →
`122b90a7dc7460e7a9fedc31ab0ee17602b744124eab9fb9b9a7e4770485523a`.

The wallet picks fresh rho/rcm for its ANML and ERTH notes (both v2 to its
own address) and writes their ciphertexts **before** proving the passport,
and sends exactly those ciphertexts in MsgRegister and to /gas/register. A
binding is single-use: a registration whose binding has landed is never
resent; every registration prepares fresh notes. current_date must be a
calendar date (YYMMDD; 250231 is refused); the wallet checks before
broadcast. MsgRegister's fee bundle carries the registration record (§6).

**Referral [chain].** MsgRegister names its referrer by `affiliate_handle`
(15) alone, "" for none. The chain mints the referrer's half at execution
to the address the handle resolves to then, as an open note (§5):

    pc  = H(TAG_PC, handle owner_pk, rho, rcm)
    rho = H(Tag("earth.referral"), passport nullifier, U64(leaf_index), U64(0))
    rcm = H(Tag("earth.referral"), passport nullifier, U64(leaf_index), U64(1))

(zk/privacy.ReferralOpening; leaf_index the new identity leaf). Its
`shielded_mint` event carries owner_pk, rho and rcm (hex) with amount and
position; the handle owner's wallet takes it from the notes stream by its
own owner_pk (§19). Vectors `referral_opening` (five (nullifier,
leaf_index) pairs with rho, rcm, and the pc and cm of 5 ERTH to
OwnerPK(7100+i)).

**Referral capture [wallet].** A referrer comes only from the verified link
`https://erth.network/ref/<handle>` (Android App Link, iOS universal link;
exactly that host, path and a valid handle) or the Play install referrer
(`referrer=<handle>`). There is no custom scheme. First capture wins; the
registrant sees it and may remove or replace it. The handle is resolved
from the whole directory when the registrant confirms the passport details
(live in a fresh copy and in the chain's own directory, §14); one that does
not resolve is cleared, and a wallet never names its own address.

**Gas grant [wallet + backend].** `POST /gas/register` is the only grant.
Body (bytes as standard base64): `proof`, `public_signals`,
`signature_algorithm`, `dsc_der`, `idc`, `pc_anml`, `pc_erth`,
`ciphertext_anml`, `ciphertext_erth`, `affiliate_handle` ("" for none;
never `affiliate_pc` / `affiliate_ciphertext`, which the backend refuses
with a 400), `pc_gas` and `ciphertext_gas` (a fresh v2 note to self, 177
bytes, required), and optionally `pow`. The backend rebuilds MsgRegister
from it and checks it as the chain would. Only the registration's confirm
sheet offers it; every other sheet whose fee the balance cannot cover says
where that fee comes from (shielded ERTH for a private action: shield some
or receive privately; the public account for a signed one: unshield or
receive) and offers no grant.

**Proof of work** (backend services/pow.py): `"pow": {"ts": <int>,
"nonce": "<str>"}`, a hashcash stamp:

    SHA-256( "earth-gas-pow/v1:" + ts + ":" + binding + ":" + nullifier + ":" + nonce )   (ASCII)
    with at least `bits` leading zero bits

ts unix seconds (±600 s), binding and nullifier `public_signals[1]` and
`[2]` exactly as sent, nonce a lowercase hex counter. The wallet asks `GET
/gas/pow` for `bits` (its `version` must be `earth-gas-pow/v1`), stamps at
it (off the main thread, cancellable, with progress; 22 bits is a few
seconds), posts; on 428 it makes a fresh stamp at the answer's `pow.bits`
and posts again (at most 4 rounds); it keeps a stamp for the next try only
after a 503 or 429 (the server gave it back; reused within 300 s), never
after a 403. It works for at most 24 bits: a server asking more is refused.
The gas service's refusals carrying the chain's text get the chain errors'
sentences.

**Recording [wallet].** The moment the node accepts the registration
(CheckTx code 0, before waiting for its block) the wallet persists a pending
registration {tx hash, dsc_key, passport nullifier, public signals, country
hint} and marks the fee bundle's spends pending. The leaf index (the tx's
`register` event `leaf_index`) and activated_at (its block time) are filled
in when the wait returns, or by the next sync, which looks the tx up by
hash; a tx that failed in its block is kept as a failure for the UI (a new
registration replaces it). Every sync then tries to resolve it: once the
local identity tree has the leaf, the country is found by recomputing the
leaf over the hint, unknown (0) and every A..Z pair, each with
predecessor_at 0 and activated_at (a switch or re-entry); the match fixes
the identity's predecessor_at; the identity record is written and the
pending one dropped. It is never dropped unresolved (a leaf that does not
match is an error shown to the user, the record kept). Restore from the
mnemonic: §19.

**Fresh identity [chain + wallet].** The chain refuses a registration to
any idc registered before, by any passport (error 1130, ErrIdcUsed, in the
ante before the proof; genesis `used_idcs`, field 23). Every first
registration, switch and re-entry is to a fresh identity secret: the
registering wallet's next identity generation (§2), so no registration ever
needs a new recovery phrase. The register proof outputs the idc of the
witness `id_secret` (§9), so the wallet proves with that generation's secret.

- **Which generation [wallet].** The wallet keeps, per generation, what that
  identity holds (its registration, handle, split, moves: one slot each) and
  the generation it acts as: the newest whose registration it matched
  (committed, or found by a restore), or the newest a state record names.
  Membership proofs, binds, casts and the handle owner use that generation's
  secret. A generation is used when a registration record of it exists (it
  reached a block, failed or not: the record lands with the fee), a
  registration of it matched, or it is below the floor. A registration a
  node said committed whose leaf has not matched is not reused either, but
  it is not a record: it moves the next generation no further than N (8,
  §19) past the highest recorded one, since a committed result from an http
  own node is anyone's on its network. The next
  registration uses the lowest generation above every used one; a sent
  registration that has not landed keeps its own, so a retry is the same
  identity. Skipping a generation whose registration failed costs nothing.
  Nothing here asks the chain about an idc: it is all the wallet's own
  records and its local identity tree.
- **Floor.** Only a structured refusal raises the floor past the refused
  generation: CheckTx's code 1130 with codespace `personhood`, from a node
  reached over https (the node that answered, not the one in use when the
  answer is handled), or a /gas/register 403 whose `kind` is `idc used`.
  Text never does (a simulate's message, an http own node's answer, a gas
  refusal without its kind: anyone on that path can write it); it only
  prompts a sync, which moves the wallet on if one of its records names the
  generation, and otherwise the wallet keeps it and says the refusal could
  not be confirmed. The floor never goes past the highest generation with a
  record or a matched leaf plus N (8, §19), so every registration is within
  N of the one before it and a restore reaches it; a structured refusal at
  that cap asks for a new wallet. The user starts the registration again
  (a new proof, bound to the next idc).
- **Re-entry** (the registration lapsed) and a **switch** (another wallet's
  next generation, or this wallet's own: "a fresh identity in this wallet")
  are both just a registration of the next generation; the chain appends the
  succession from the passport's last idc either way (§8), and what the
  previous identity holds moves with §14's moves. A registration that
  prepared a generation which landed meanwhile is refused before anything is
  sent (`IdentityUsed`: prepare again).
- **Which fresh identity.** A compromised recovery phrase exposes every
  generation: only a new wallet (a new phrase), then a switch to it, helps. A
  compromised identity secret alone (rare: it exists only in memory, derived
  from the phrase) is answered by the next generation in the same wallet.
  The switch screen offers both and says so.

**Chain errors explained.** personhood 1130 ("This identity has been
registered before, and the chain accepts each identity once. The wallet has
moved on to your next identity, from the same recovery phrase: start the
registration again."), 1127 (a switch proven under another
Document Signer than the live registration's: "This switch was refused. A
switch must be proven with the same passport you registered with …"), 1113
(a signer's daily cap, switches included: "Today's limit for passports
from this issuer has been reached. Try again tomorrow.").

## 14. Handles, caretaker split, identity moves

**Handles [chain].** Lowercase a-z, 0-9, -; 3-32 characters; no dash at
either end; no case folding (the wallet lowercases what is typed and drops
a leading @). MsgBindHandle: holding a handle, the same handle renews it
(lease now + handle_lease_seconds, the address may change), another changes
to it (the old one is freed at once); holding none, a claim; handle and
address both empty: release at once. The address is canonical lowercase
`erthz1…`. MsgMoveHandle hands a live handle to the successor identity's
`new_nullifier = H(TAG_SN, new_id_secret, Scope("handle"))` with a move
proof (§9): only along the chain's succession leaf from
the holder's identity to the same passport's next one, while that successor
is live. A failed proof is error 1129 (invalid move proof). Without a move,
after a switch the old identity's handle and split persist, unchangeable,
until their leases end, and the new identity claims or casts under the
predecessor bound. Lifecycle: live
until expires_at; then until renewal_until (= expires_at +
handle_renewal_seconds, param 26, default 30 days) reserved to its owner and
not resolving; then free. handle_lease_seconds is param 27 (default 365
days). Errors (codespace personhood): 1121 (not a live handle, as a
registration's referrer), 1122 (taken), 1125 (this identity moved its
handle away), 1126 (its caretaker split), 1116 ("renew it before moving
it"). Each directory entry carries `owner` (field 6): the handle-scope
nullifier that holds it, 64 hex digits.

**Caretaker split [chain].** MsgSetCaretaker casts, refreshes or (empty)
clears the split (1-20 options, percent summing to 100); it lapses at
expires_at (the `set_caretaker` event; R = caretaker_vote_seconds, default
365 days) unless cast again. MsgMoveCaretaker hands the live split and its
expiry to the successor's `H(TAG_SN, new_id_secret, Scope("caretaker"))`,
with a move proof in the caretaker scope.

**Lease bounds [chain].** `GET /earth/personhood/v1/lease_bounds` (int64s as
strings): block_time, activation_margin_seconds, handle_lease_seconds (the
longest ever in force), handle_claim_bound, caretaker_lease_seconds (a held
longer lease after a cut included), caretaker_cast_bound,
caretaker_lease_hold_until. **[wallet]** Checked before use: leases in
1..10 years, the margin in 0..10 years, handle_claim_bound = block_time −
handle_lease_seconds − margin and caretaker_cast_bound = block_time −
caretaker_lease_seconds − margin, else refused. Every bound below comes from
here, never from Params.

    L(lease) = max(0, floor_hour(block_time − lease − (activation_margin + 600)))   (saturating)

Strictly below the chain's bound with 600 s of clock margin, rounded to the
hour so it says nothing about when the tx was made. Every wallet names the
same L, fresh registrants (predecessor_at 0) included: they meet it, so a
proof does not tell a fresh identity from an old one.

**Bounds the wallet names [wallet; the chain checks them in its ante,
before the fee bundle is spent].** It refuses locally (`NotYet`, with the
wait) when its own identity does not meet them:

| msg | max_activation | max_predecessor |
| --- | --- | --- |
| MsgClaimAnml | (day − 1) × 86400 | no bound |
| MsgSetCaretaker, non-empty split | no bound | L(caretaker_lease_seconds) if met; else no bound (see below) |
| MsgSetCaretaker, clear (empty split) | no bound | no bound |
| MsgBindHandle claim, renew, change | no bound | L(handle_lease_seconds) if met; else no bound (see below) |
| MsgBindHandle release (needs a held handle) | no bound | no bound |
| MsgMoveHandle, MsgMoveCaretaker | no bound | no bound |
| MsgVoteProposal, MsgVoteRemoval | BallotInputs.max_activation | BallotInputs.max_predecessor (field 7) |
| MsgProposeRemoval | no bound | day × 86400 − 86400 (day: the chain tip's UTC day) |

When the identity does not meet L: if the wallet knows what it holds there
has lapsed (a handle past its expires_at, in its renewal period; a split
past the chain's own expiry) the tx is refused locally (`HandleNotLive`,
`CaretakerLapsed`; iOS `NotYet.lapsed`) with the date it may act; otherwise
(it holds a live one, or cannot tell after a restore) it goes out with no
bound, and the chain refuses a holder of nothing live in its ante at no
cost, which the wallet reports as `NotHeld` with the wait. A claim for day
d opens once activated_at ≤ (d − 1) × 86400, so a fresh registration first
claims on the day after next; day 0 is refused.

**The directory [wallet].** Every lookup reads the whole directory: the
backend's `GET {base}/handles?from_index=&limit=1000` (rows [handle,
address, status, expires_at, renewal_until, owner]; owner optional, 64 hex,
any case accepted; a snapshot at `height`, read from index 0 in aligned
pages until `last_page`, started over (at most 3 times) when `height`
changes between pages), falling back to the chain's `GET
/earth/personhood/v1/handles?start=&limit=1000` from the first page (`next`
must be the page's last handle). There is no per-handle query anywhere
(`Query/Handle` is never used). A directory is refused whole when out of
handle order, a status other than live/renewal/free, a malformed handle, a
row count other than `size`, more than 250,000 rows (also checked against
page 0's `size`), an address longer than 256 characters, or an entry whose
times no lease has (not 0 < expires_at ≤ renewal_until ≤ now + 10 years).
Cached 10 minutes. An entry whose expires_at has passed by the wallet's
clock is treated as in its renewal period (not payable). Lease params are
taken at most 10 years; a set_caretaker expires_at outside (0, now + 10
years] is replaced by the block time + R; reminder and countdown arithmetic
saturates.

**Paying a handle.** Send accepts "@handle" or a bare handle. Before the
confirm the wallet reads a fresh copy (at most 60 s old) and the chain's
own directory (also whole, also at most 60 s old): the handle must be live
in both with the same address, else nothing is paid. The confirm shows
"@handle · erthz1xxxxxxxx…yyyyyyyy". Funding: a private MsgSend to the
address when the shielded balance of the asset covers it, else MsgShield
from the public balance whose note is minted to the handle's address (pc of
its owner_pk, 177-byte v2 ciphertext to its ek_pub; the amount is public,
the recipient is not).

**Squaring the store with the chain [wallet].** After a sync (Home and the
handle screens) every wallet reads the chain's whole directory (not the
indexer's stream) and, unless a handle move is in flight or the read
predates the store's last change: drops a held handle the chain swept
(absent or free) or whose entry names another owner; with none held and
not moved out, adopts the single non-free entry whose `owner` equals its
own `H(TAG_SN, id_secret, Scope("handle"))` (an entry merely naming its
address is never adopted: anyone may bind any address); and refreshes the
held handle's expires_at (`handle_expires_at` for `handle_expires_for`,
from its bind's `handle_bound` event, else the block time + the lease). While
no handle is held, entries naming the wallet's address whose owner is
absent are shown as unverified, with a renew-only bind; entries with
another owner are not shown. Renew (the held handle, reminders, the address
cards) binds only the handle held, or, holding none, the one named; a bind
that would change the held handle is refused locally, and address cards are
hidden while a handle is held.

**Moves and switching identity [wallet].** A switch is the same passport
registered from another wallet on the phone. **A move comes after the
switch:** the move proof needs the succession leaf the switch appends and
the new identity's live leaf, so once the new registration has landed (and
its block's identity root is recorded), the phone proves the move with both
wallets' identity secrets and moves the handle (only a live one;
`HandleNotMovable` otherwise) and the live caretaker split to the new
identity's nullifiers, with state records to both (§6). It must do so while
the new identity is still the passport's live one (before any further
switch).

- **Who proves and pays.** The old identity's wallet builds the move: it
  holds what moves, and a switched registration mints nothing to the new
  wallet, so the fee comes from the old wallet's private ERTH. It syncs
  first, then takes, from its own identity tree (verified against the chain
  at that sync), the new identity's leaf at the index the new wallet's
  registration record names (`Successor`: the new wallet's keys and its
  IdentityRecord) and the succession leaf. A zeroed successor leaf (it
  switched again or lapsed), a leaf that does not match the record, or no
  succession from this identity to that one is refused before anything is
  laid out (`MoveNotPossible`).
- **succession_index.** The chain appends the succession leaf in the same
  tx, right after the new identity leaf, so the wallet looks at the new
  leaf's index + 1 first and searches the rest of its local tree only if it
  is not there. Nothing asked names either leaf.
- **Within one wallet.** When the previous identity is an earlier generation
  of the same wallet (a re-entry after a lapse, or a fresh identity), the
  wallet moves from that generation's slot to the current one's: both
  secrets come from the one phrase, the fee from the wallet's own ERTH, and
  both state records (moved out, holds) go to its own address tagged with
  their generations (§6). The move is recorded in both slots before the
  broadcast and settled like any other.
- **The offer.** Identity looks first at this wallet's own earlier
  generations (the current one minus 1 down to minus 8; only the leaf right
  after the identity's own is compared, where the chain appends the
  succession), then among this phone's other wallets (the idc each acts as)
  for the one whose idc forms a succession leaf with its own in its local
  tree (at most one: the passport's previous identity), syncs that wallet,
  and offers "Bring your handle @… to this identity" and "Bring your
  Caretaker split to this identity" for what it still holds, with the fee
  shown against that wallet's ERTH. A switch from a wallet whose phrase is
  lost finds nothing to offer: the move proof needs its secret. The switch
  screen itself moves nothing and says so.
- **When to move.** A move must land while the new identity stays live
  (until the passport's next switch) and before the lease end of what it
  moves: only a live handle or split moves, and the old identity can no
  longer renew either. That lease end is the deadline. A move landing right
  after the switch links the handle, its owner_pk and the split to the
  passport's public registration record by timing (ORCHARD_DESIGN 6.6), so
  the offer suggests waiting a random delay (6 h to 3 d after the
  registration's block; the wallet draws it once), but never later than 3
  days before the earliest lease end of what is still to move; with less
  room than that it says to move now and why. The user chooses: move now,
  or be reminded at the suggested time; the reminder names the time left
  and grows urgent within the last 3 days, and stops at the deadline. The
  deadline is read again whenever the wallet refreshes its reminders (at most
  every 10 minutes), not only when Identity opens; once nothing is left to
  move (moved, on its way, or lapsed) the suggestion ends. The
  wallet never sends a move on its own; a move spends a fee and only the
  user starts it.
- **Renew first.** The live identity can renew its handle and refresh its
  split; after a switch or a lapse it cannot. So the switch screen asks to
  renew first a handle or split whose lease ends within 30 days, and from 30
  days before the registration's year ends the wallet reminds the user to
  renew one whose lease ends within 30 days after it: a move after the
  switch or renewal then has a full lease to land in.
- **One step only.** A move goes from an identity to its immediate
  successor while that successor is live. After a further switch whatever
  is still on the older identity can never move. The switch screen warns,
  and asks the user to move first, when the current identity's predecessor
  (on this phone) still holds a handle or split. Without moves, the new identity waits until
everything its predecessor could hold has lapsed (lease + 1 day). The mover
records `*_moved_out` and never casts or claims again.

- A move is written to both stores at the moment its hash is known, before
  the broadcast: the mover's as an outgoing pending move (it still holds
  what it moves), the new wallet's as incoming (it holds it, pending). A
  refusal (CheckTx, no connection) undoes both; a tx that failed in its
  block, or that the chain does not know once past its timeout_height, is
  undone by each wallet when it settles its pending moves by hash (every
  sync, and "Check the moves again"); a committed one is applied, and its
  state records settle it too. A failed write to the new wallet's store is
  kept for a retry.
- The UI shows a move as done only once confirmed; a move in doubt is
  shown as pending on the offer, with "Check the moves again".
- The first confirmed move fixes the target wallet (by store id); a move in
  flight holds it only while in flight, and a refused, failed or expired
  one frees it. A target whose identity moved a handle or split away, or
  that holds one of its own, is refused before anything is sent; one with a
  registration is warned about.
- The switch screen requires the new wallet's recovery phrase be backed up;
  the phrase is shown only after a fresh PIN or biometric unlock (counted
  against the unlock backoff), dropped when the screen is paused or left,
  and the backup box can be ticked only once it was shown. It explains that
  a lost wallet's handle and vote cannot be moved, and that a target whose
  identity already moved one away, or holds one, cannot take a move.

## 15. Staking

All staking msgs carry a fee bundle; every stake proof (Delegate, Restake,
Undelegate, Redelegate) names Query/DebtTree's current `clear_before` and `root`
(read when the action starts), whether or not it clears a label (a proof
naming them only to clear would be linkable to the
public redelegation into that validator). **[chain]** The chain takes
clear_before within [ClearBefore(now) − 3600, ClearBefore(now)] and the
current root (a slash changing it between the read and the block refuses
the tx at no cost: "try again" re-reads and re-proves). Both are 0 only
while the block time is below the window (no real chain), as the chain then
requires.

**Lane A [wallet].** Every note-moving msg spends at most two notes of the
msg's denom (at most one labelled) and creates exactly one note back (the
merged note, the change, or a zero note on a full exit: amount 0, a real
commitment). With nothing of ours to spend (a first delegation) slot 0 is a
padding input: amount 0, fresh rho and rcm, nullifier H(TAG_SNF, nk, rho,
0), so nf_0 is never zero; slot 1 pads likewise when one note is spent.
Each slot also publishes its Groundworks tag H(TAG_GW, nk, rho) (a padding
slot's from its padding rho). Anchor: the wallet's
chain-verified stake root (the empty tree's root before the first note).

**Clearing.** A labelled input whose `move_time < clear_before` clears at
amount − exposed + retained (retained = the debt row's, or all of exposed
when absent), the output unlabelled. While the window is open the labelled
part cannot leave: undelegate and move take only amount − exposed, and
the wallet refuses more up front with "moved stake can move again after
<date>" (date = move_time + window, UTC). Once clearable, the haircut
(exposed − retained) is shown on the confirm sheet and sent as shown (a
larger one by the time of sending is refused as QuoteChanged, before
proving).

**Debt tree reads.** Only when a label is cleared or voted, and whole: the
indexer's `{base}/debt_rows?from_index=` (aligned pages of 1000 from leaf 0,
rows [index, key hex, retained, height, updated_height], `size`, `root`;
indexes contiguous from 1), else Query/DebtTree pages
(`/earth/shieldedstaking/v1/debt_tree?start=&limit=`, at most 1000), built in
insertion order with the latest retained and checked against the LCD's
root (a mismatch drops the indexer's rows and rebuilds from the chain). The
last two trees are kept by root.

**Validator list.** Every staking quote, picker, stake value and validator
name comes from x/shieldedstaking `Query/Validators`
(`/earth/shieldedstaking/v1/validators?pagination.limit=200&pagination.key=`),
read whole: the first page's `height` (int64 as a string) fixes the
height, every later page is asked with `x-cosmos-block-height: <height>`
and must answer that same `height`; a page from another height, or one the
node cannot serve at it, starts the read over (at most 4 reads, then an
error, never a mix of two states). An entry: `validator`; `staking`
(x/staking's Validator: `operator_address` "" for a book whose validator
x/staking removed, which comes on the last page; `status`, `jailed`,
`tokens`, `description.moniker`, `commission.commission_rates.rate`);
`tombstoned`; `delegatable` and `refusal`; `book` (`pending_delegation` P,
`pending_undelegation` U, …); `backing` B, `supply` S, `rate`;
`delegation` D, `rewards` W; `redelegations` [{`dst_validator`, `entries`,
`counted_entries`}]. Integers are decimal strings of at most 80 digits; a
duplicate validator, a looping next_key, an entry whose
`staking.operator_address` is another's or more than 10,000 entries refuse
the read. The list is read again on every sync and every quote (a quote
reads it when the user reviews it), kept in memory for pickers and names;
the stake pickers offer bonded validators with `delegatable` true. The
wallet never asks about one validator (Query/Validator, x/staking's
`validators/{addr}`, `Query/Redelegation`): asked just before a public msg,
that ties the asking IP to the intent.

**Stake vintages [chain] (ORCHARD_DESIGN 8.9).** A stake note's
asset names its validator and its vintage, the UTC month (YYYYMM) its stake
was last checked in (delegated, credited by a move, or moved by a
check-in):

    VintageDenom(v, m, base) = derth/<v>                 m == base
                               derth/<v>/<%06d m>        otherwise
    asset                    = AssetID(VintageDenom(…))

- **Base vintage.** One month a chain keeps the unsuffixed denom: the
  chain's genesis month. The suffixed
  spelling of the base month is another asset the chain never supplies.
  A denom parses in both forms (`ParseDerthDenom`: the unsuffixed form is
  month 0, read as the base vintage); a suffix is exactly six digits of a
  valid month (year 2000–9999, month 1–12).
- **Live, retiring, retired.** A vintage is live in its own month and the
  12 after it, and retires at 00:00 UTC on the 1st of its month + 13
  (`retires_at`). From then until the first epoch end after it, it is
  **retiring**: still in its validator's book and earning, but every msg
  on it is refused (by time) and it cannot be withdrawn yet. At that epoch
  end the chain books its value, floor(S_m × B / S) at the live rate, into
  one held private undelegation (a `RetiredVintage`, its record already
  UNBONDING) and it is **retired**: withdraw-only, pro rata. Its
  Groundworks votes end at the boundary; gov snapshots still count a
  retiring vintage.
- **The clock.** The current month is the block time's; a delegation,
  a move's credit and a check-in land in it. **Grace:** during a month's
  first `VintageGraceSeconds` (3600 s, = ClearBeforeSlackSeconds) a credit
  may still name the previous month and lands there (live for 12 more
  months): a proof built before 00:00 UTC on the 1st and included after
  it. The wallet computes the same context from the LCD's latest block
  time (`Vintages.at`, vectors `grace`).
- **Naming a vintage in a msg.** MsgDelegate, MsgRestake, MsgUndelegate,
  MsgRedelegate and MsgStakeVote carry `vintage` (lane A's notes; a
  delegation's credit): 0 names the base vintage,
  any other value must be a valid month and is appended to the sighash
  (§12). The wallet always names the month. MsgRedelegate and MsgCheckIn
  carry `credit_vintage`, the month of the credit lane's `cr_asset`: 0
  names the current month; a named one must be the current month or, in
  the grace, the previous one. The wallet names the month its proof's
  credit used, so a proof built just before a month ends is still taken
  in the next month's first hour. A delegation's `vintage` follows the
  same credit rule. The chain refuses a month not begun, a credit to any
  other month, a check-in from the credit month or later (1122,
  `ErrVintage`) and any msg on a retiring or retired vintage but a
  withdrawal (1121, `ErrRetiredVintage`); the ante and the handler agree,
  so a CheckTx-admitted tx is never refused for this in its block.
- **Lanes the chain supplies** (each msg's `StakeLanes(vc)`): lane A's
  asset is the msg's vintage's denom; a move's credit lane is dst's
  `credit_vintage` denom; a check-in's lanes are `from_vintage`'s denom
  (v_in 0, v_out amount) and the credit month's (cr_v_in amount,
  cr_move_time 0); a stake vote's `asset` is its vintage's denom (vectors
  `public_inputs`).

**Check in (MsgCheckIn).** Moves `amount` derth of an older live vintage
at a validator into the credit month, so it earns and votes for another
13 months. Lane A spends the note in `from_vintage` (v_out = amount; a kept
label's exposure comes back as its change, still labelled, else a zero
note); the credit lane merges the amount into the wallet's unlabelled note
of the credit month, or pads (unlabelled: the circuit requires it). The
bundle pays the fee only; nothing moves in x/staking and the stake's value
does not change. The Groundworks split rides along (lane A's vote in
`from_vintage`, the credit's in the new month). Amount, validator and both
months are public. Gas: 100,000 + 300,000 + proof + note_gas × 8. The
response's `vintage` is the credit month. **[wallet]** One "Check in"
button, shown from 30 days before the oldest live vintage holding stake
retires (the row warns "Check in by <date>", and a reminder fires, §20);
one confirmation sends a tx per note in turn, oldest first, syncing between.
A note whose whole amount is moved-in stake in its window has nothing to
check in yet; part of a note's exposure staying behind is said on the sheet
("… stays behind until <date>").

**Withdraw a retired vintage.** MsgUndelegate naming the retired month:
the proof spends the note (v_out = d, a zero note back unless an open
label keeps its exposure), no `groundworks_split` and a zero `vote_tag`
(1121 otherwise). The chain pays w = floor(d × remaining_value /
remaining_supply) (all of remaining_value for the whole remaining supply)
to `pc`, split off the vintage's held payout under its record: at the
record's maturity, or in the next block once it has matured; a slash
before then reaches it. Event `shieldedstaking_retired_withdrawal`
(validator, vintage, derth, value, epoch, payout_id, remaining_supply,
remaining_value) instead of `shieldedstaking_undelegate`; the wallet reads
its epoch, value and payout id from either. **One note's worth:** w must be
at most 2^63 − 1 uerth (1103 otherwise), so a larger share leaves in
parts: each the largest d with floor(d × V / S) ≤ 2^63 − 1, i.e.
((2^63) × S − 1) / V, against the vintage as the last part left it (at
most 16 parts, a tx each on the one confirmation, syncing between; the
sheet says how many). A withdrawal before the epoch end has booked the
vintage is refused (1121, nothing spent): the wallet says "it can be
withdrawn from <the current epoch's end_time>".

**Vintage reads [wallet].** Never `Query/Vintages{validator}` (for
explorers: it names a validator).

- `Query/VintageInfo` (`/earth/shieldedstaking/v1/vintage_info`):
  `current_vintage`, `base_vintage`, `next_retirement`. Read once a chain
  for the base vintage (kept in state as `base_vintage`).
- `Query/VintageBooks` (`/earth/shieldedstaking/v1/vintage_books`, paged
  by `pagination.key` = the previous `next_key`, at most 100 entries a
  page, `offset` refused), read whole and filtered on the device: the
  clock as above and `entries`, each `{validator, vintage, denom, state
  ("live" | "retiring" | "retired"), supply (live or retiring), retires_at,
  retired (RetiredVintage: supply, value, payout_id, epoch,
  remaining_supply, remaining_value, retired_at), record (the held
  payout's UnbondRecord while value is held), expected_completion}`. Read
  only when a held vintage is past its retirement: for the row's state
  (kept a minute) and afresh for a withdrawal's quote. A looping next_key,
  or more than 1,000 pages, refuses the read.
- **Payout timing.** `expected_completion` (unix seconds) is the record's
  exact completion while UNBONDING, an estimate (the current epoch's end +
  unbonding_time) while PENDING or retiring, 0 once MATURED or nothing is
  held. The withdraw sheet shows "In the next block" for a matured record,
  else about expected_completion + 15 minutes, else the epoch estimate
  (below); the pending undelegation keeps that time as its `due_by`.
- The rows (Android): live "Earning · check in by <retires_at, as a local day>";
  within 30 days "Check in by <day>" (warning); retiring "Retiring ·
  withdraw from <the current epoch's end_time>" (nothing to tap); retired
  "Not earning since <day> · Withdraw".

Wire conventions: `GroundworksVote` field 11 (`split_expires_at`) is
reserved and stake votes carry no lease (action `retired` when the sweep
drops a dead vote); `shieldedstaking_slash_debt` carries `late_moves` (a
slash past a move's window charges no note); x/staking `unbonding_time` is
capped at 364 days.

**Delegate.** MsgDelegate merges `amount` uerth (released by the bundle)
into the validator's note of the current vintage (v_in = derth), names that
month as `vintage`, and names `derth`, the derth the chain credits (bonded
in the same block):

    derth = floor(value × S / B) − ceil(floor(value × S / B) × 10 / 1e6)     (S = 0: value, B = 0 required)

from the list's backing B and supply S, read when the user reviews (the
confirm sheet shows the derth). A validator whose entry is not
`delegatable` is refused up front with its `refusal`. Both amount and derth
must be at least min_delegation. A rate that moved past the margin is
refused in the ante (1103, no cost). A quote from last month still sends
during the grace (its month named); after it, it is shown again.

**Restake.** MsgRestake merges two notes of a validator's vintage into one, only on
the user's tap (Earn "N notes · tap to merge"; offered when at most one of
the two is labelled). It is also the Groundworks vote tx (below): the
validator's notes respent onto one note with the split.

**Undelegate.** The confirm sheet shows the value floor(amount × B / S)
from the list, read when the user reviews. The stake proof spends `amount`
derth (v_out = amount, change back). `pc` is a fresh pool note opening of the wallet's own and
`ciphertext` its 177-byte v2 ciphertext to its own address. At maturity the
chain mints `value × payout / requested` uerth to pc in the EndBlocker (at
most 2^63 − 1 a note: a larger payout is several `shielded_mint` rows with
the same ciphertext, each its own position and amount); sync finds every
one by trial decryption. Nothing is sent to claim it. The
`shieldedstaking_undelegate` event carries validator, derth, value, epoch
and payout_id.

**Pending undelegations [wallet, local only].** The wallet records each
undelegation (`pending_unbonds`: tx_hash, validator, derth, pc, started_at,
until = timeout_height, confirmed, epoch, value, payout_id, due_by) when the
node takes the tx, fills epoch, value and payout_id from its committed
event, and drops it when a synced note of its own carries that pc (paid),
or when the tx was refused, failed in its block or is missing past its
timeout_height. `due_by` is computed once, at confirmation, from chain-wide
timing alone (the current epoch's start and end, epoch_seconds, x/staking
unbonding_time): an epoch e not ended yet ends (e − current) epochs after
the current one's end (at least its start + epoch_seconds); an ended one at
start(current) − (current − 1 − e) × epoch_seconds; then + unbonding_time +
15 minutes; no answer on overflow. The wallet shows "Unstaking (private),
arrives by about <due_by>" until paid. The record survives a same-chain
reset; a restored wallet has none (the payout is still found). The chain's
per-id `Query/UnbondPayout` is never asked: the id is on the undelegate
tx's event, so a query for it ties the asking IP to that undelegation.

**Move stake (MsgRedelegate).** Lane A spends `amount` derth of src's
named vintage (free value only) with the change back. The credit lane
merges what arrives into the wallet's largest unlabelled note of dst's
credit month (named as `credit_vintage`; the quote's month, still taken in
the grace) (cr_in; none: a padding input,
so a second note beside a labelled one) and creates a labelled note:
move_key = the credit nullifier (cr_nf), move_time = the LCD's latest block
time (the chain takes it within 600 s before its block, 1120 otherwise, no
cost), exposed = cr_v_in = dst_derth. Quote, from one read of the list: dst
must be `delegatable` (else refused up front with its `refusal`); u =
floor(amount × B_src / S_src) (at least min_delegation); what arrives is u
when the value leaves src's queue first (src's `staking.status`
BOND_STATUS_UNBONDED, or removed, or its bonded part D − U ≤ 0) and the
queue P + W covers u (the move withdraws W into it first), else u − 1,001
(the chain splits u pro rata between the queue and the bonded stake; a
bonded part of at most 1,000 stays, and x/staking may truncate a uerth);
dst_derth = the delegation formula on what arrives at dst's book (at least
min_delegation). Gas is simulated, the limit the simulation + 10% (§11)
plus, when src's `redelegations` entry for dst has `counted_entries` < 1,024
≤ `counted_entries` + 51 (the pair may reach the cap within the tx's
timeout), the merge it would then pay: (`entries` (at most 1,024) + 51) ×
2,500 + 128 × 20,000. The fee cap allows the pair's x/staking record at
its worst (§11). The confirm sheet shows the derth that arrives,
the window and any haircut. The `shieldedstaking_redelegate` event carries
credited, move_key, move_time; the wallet never queries a move
(Query/Redelegation and Query/Move are never asked).

**Groundworks votes [wallet].** The wallet keeps one split
(`groundworks_split`, option → percent; Android state.json
`groundworks_split`, `groundworks_chosen`; iOS `groundworksSplit`,
`groundworksChosen`). With a split, every stake msg it builds (Delegate,
Restake, Undelegate of live stake, Redelegate, CheckIn) carries it as `groundworks_split`, and each output votes:
vote_tag = H(TAG_GW, nk, out_rho), vote_weight = the output's unexposed
amount (lane B: credit_vote_tag / credit_vote_weight, the unexposed part),
and a kept label's exposure is published pending (pending_key/time/exposed;
the credit's is implied). An output votes only if its whole amount (weight
plus pending) × its validator's `epoch_rate` (the validator list) is at
least `min_position`; with no voting output the
msg carries no split. Without a split nothing votes, and every proof still
cancels whatever votes its inputs carried.

- **Vote, change** (Govern tab, Groundworks: "Vote", "Change vote"): the
  split is saved as chosen, then one MsgRestake per live vintage with
  stake, each respending (and merging up to two of) that vintage's notes
  onto one note that votes; while more notes remain
  mergeable the restake repeats (at most 8 a validator). Each restake is
  its own tx on the one confirmation; the wallet syncs through each
  before the next, so each pays its fee from what the last left.
- **Stop voting**: the same restakes with an empty split; the votes are
  cancelled and none cast.
- **Reading votes.** `/earth/shieldedstaking/v1/groundworks_votes`, the
  whole listing paged (never `/groundworks_votes/{id}`, and nothing asks
  about one tag); the wallet picks its own by its spendable notes' tags.
- **Restore.** With no split chosen on this device, the wallet adopts the
  split of its latest vote on chain (highest id among votes under its
  tags), so its next stake tx carries the vote forward instead of
  cancelling it. A split chosen here (cast, changed or stopped) is never
  replaced by the chain's.
- **Moved stake.** No re-vote after a move: its exposure votes pending
  and the chain counts it when the move's window closes. Govern shows
  "Voting X of Y ERTH" (X counting pending derth at its validator's rate)
  and, while any is pending, "Moved stake counts from <date>" (the latest
  `matures_at` among the wallet's votes).
- **No lease.** A stake vote counts until its note's vintage
  retires: the chain drops it at the boundary (event action `retired`), and
  a check-in carries the split into the new vintage. Nothing to renew.

The privacy cost (§7): while it votes, a wallet's stake txs at a validator
link to one another through the tags each publishes and casts.

**Stake votes (MsgStakeVote, no stake proof).** One msg votes up to two
eligible derth notes of one validator with one weight; nothing is spent or
re-minted, so a note votes on every concurrently open proposal.

1. **Snapshot** from the LCD `Query/Snapshot`
   (`/earth/shieldedstaking/v1/snapshots/{proposal_id}`), never the indexer
   (the proposal id is public, so asking names nothing of the wallet): root,
   tree_size, height, nf_root, nf_size (the nullifier tree's leaf count,
   sentinel included; 0 = nothing inserted), and the validators' rates (the
   weight shown uses them). A snapshot without nf_root takes no stake vote.
   Cached per proposal, dropped with every other per-chain cache when the
   store's genesis changes. A snapshot past the local stake tree is "sync
   first".
2. **Note paths** in the wallet's stake tree of the first tree_size leaves;
   that tree's root must be the snapshot root. A note at position ≥
   tree_size cannot vote. Spent notes' openings are kept (never pruned), so
   a note spent after a snapshot still votes on it; its outputs cannot.
3. **Nullifier tree.** The first nf_size − 1 stake nullifiers in insertion
   order (nf_size the LCD's, so the fetch is bounded by the chain's own
   count), from `{base}/stake/nullifier-tree?from_index=&limit=1000` in
   aligned pages (page k holds leaf indexes [1000k, 1000(k+1)); leaf 0, the
   sentinel, is never a row; rows [index, nullifier, height], indexes
   contiguous; a leaf already held must be served identically; more than
   1000 rows is inconsistent), with the LCD
   `Query/StakeNullifierTree{start, limit}` (1000 a page) for whatever the
   indexer lacks. Its root must equal nf_root; otherwise everything fetched
   is dropped and the tree is rebuilt from the LCD alone once, else the vote
   is refused. The values are kept in memory and the last two trees by
   nf_root.
4. **Low leaf** of each note's spend nullifier: the predecessor (the
   sentinel if none) with next = the successor (0, 0 if none). A nullifier
   in the tree means the note was spent before the snapshot: skipped, but
   only when sync, too, saw the spend at or before the snapshot's height
   (a spend in the snapshot's own block is before it); otherwise the cast
   fails with an error (never a vote silently skipped).
5. **Notes.** Eligible: derth, amount > 0, position < tree_size, not spent
   at or before the snapshot's height as far as sync knows, not already
   voted on the proposal. Taken largest first, then by position, two a
   msg; a note slashed to nothing is skipped. A labelled note votes at
   amount − exposed + retained under the current debt root.
6. **vote_nullifiers** is exactly two, non-zero and distinct, in the
   proof's slot order: each note's H(TAG_VNF, nk, rho, pos, proposal_id)
   and, for a one-note vote, a padding nullifier H(TAG_VPAD, nk, r,
   proposal_id) with r a fresh CSPRNG field element (never reused). The
   padding goes in a random slot (`VoteLayout.random`). Only the notes'
   vnfs are remembered as voted; the chain records both.
   `debt_root` (11) is the current root on every vote.
7. **Weight [wallet].** RoundVoteWeight of the sum of the notes' values
   (the sum saturates at 2^63 − 1): rounded DOWN to three significant
   decimal digits, whole below 1000:

       unit = 1; while amount / unit >= 1000: unit *= 10
       weight = amount / unit * unit

   999 → 999; 1,000 → 1,000; 1,009 → 1,000; 123,456 → 123,000; 999,999 →
   999,000; 1,234,567 → 1,230,000; 123,456,789 → 123,000,000; 399,999,999
   → 399,000,000; 2^63 − 1 →
   9,220,000,000,000,000,000 (vectors `round_vote_weight`). The published
   weight names a bucket, not the exact amount, and gives up less than 1 %
   of the notes' voice. The sheet shows the weight at the snapshot rate.
8. **Prove** circuits/vote (§9); a quote simulates with random vote
   nullifiers in both slots. Gas (estimate, fee cap): 250,000 + proof
   (2,000,000) + (1 + 2) × note_gas (150,000), the same for every vote.
9. **Remember** each used slot's (proposal, vnf) the moment the node
   accepts the tx (`stake_votes`: proposal_id, vnf, tx_hash, until =
   timeout_height, confirmed); confirmed once committed. A vote that failed
   in its block, or is unknown once the chain is past its timeout_height,
   is forgotten and the note may vote again. The records survive a
   same-chain reset.
10. **Already voted (1119, codespace `shieldedstaking`).** The chain refuses
    the whole msg if any used vnf was already used on the proposal and
    names it ("vote nullifier <HEX>"; at simulate, its registered text "this
    stake note already voted on this proposal"). Refused before any mempool
    (simulate, CheckTx): the named note is recorded as voted and the vote
    laid out again without it, within the same confirmed action (nothing
    was paid; at most two re-layouts). Refused in a block: only the named
    note's record becomes final, the msg's other notes are forgotten and
    vote again. This is how a wallet restored from the mnemonic learns its
    votes.

**Casting [wallet].** The proposal screen shows one confirm sheet per
validator, in order, the next raised only after the last
tx went through and each sent only on its own tap. A validator with more
eligible notes than one vote holds first asks: "Vote in parts" (one sheet
per part; each part publishes its own weight and the parts can be linked by
validator and timing) or "Merge notes" (one MsgRestake sheet). A merge
after a proposal's snapshot does not change that proposal's vote (the
merged note is not under its root, and the spent ones still vote); the
sheet says so.

**Stake note discovery.** The stake rows stream carries no denom: a stake
ciphertext names only the asset id, so the wallet names it by AssetID over
the validator list (every status, and books whose validator x/staking
removed; the list the sync read, each candidate learned only as the hash of
its own name): `derth/<valoper>`, then `derth/<valoper>/<YYYYMM>` for every
month from 202609 (or the base vintage, if earlier) to next month. A stake
note of an asset it cannot name is not used.

## 16. Assembly and dex

**Assembly.** MsgVoteProposal and MsgVoteRemoval take their statement from
`/earth/assembly/v1/ballot_inputs?proposal_id=` / `?option_id=` (scope,
excluded_dsc, excluded_country, max_activation, max_predecessor (7), round,
ballot_id); the wallet recomputes the scope and refuses a node's that
differs. An expedited proposal
the chamber ratified and x/gov demoted votes again in round 1, a new
nullifier scope (vectors `proposal_5_0`, `proposal_5_1`).

**Dex [chain maths, wallet mirrors].**

- **Swap fee.** LegacyDec(amount) × fee / 100 rounded half-even at 18
  places, then **up** to an integer; quotes and min-out use it
  (`dex_amm.json`; iOS corecheck re-derives from x/dex).
- **Deposits.** x/dex pulls each leg rounded up, ceil(shares × R / S) with
  shares = min(⌊in_e × S / R_e⌋, ⌊in_t × S / R_t⌋); the wallet derives the
  other leg of a deposit as ceil(amount × R_other / R_typed), so the typed
  side is the binding one and at most one unit comes back as a refund.
  min_shares is the shares at the current reserves less 1 % (`dex_amm.json`
  `deposits`). ErrPoolCap (dex 1120, past 2^120) is explained.
- **Public add-liquidity.** MsgAddLiquidity carries `min_shares` (5) =
  min(⌊e·S/R_e⌋, ⌊t·S/R_t⌋) less 1 % from fresh pool and share supply
  reads; "" only for an empty pool; a read that fails refuses the deposit.
  Golden (both platforms): creator "earth1creator", pool 2, 1000uerth,
  300uusd, min_shares "148" =
  `0a0d65617274683163726561746f7210021a0d0a057565727468120431303030220b0a047575736412033330302a03313438`.
- **Private deposits** (MsgAddLiquidityShielded): one bundle releases the
  token leg and erth_amount + fee; LP shares are minted as a `dexlp/<pool>`
  note to a pc of ours; what the ratio does not take is minted back to one
  refund pc (a note per asset, both opened by the one v2 refund
  ciphertext).
- **Withdrawals** (MsgRemoveLiquidityShielded; the public MsgRemoveLiquidity
  names a note for its ANML leg): escrowed for the LP unbonding period,
  then both legs minted to pcs of ours (v2). A leg above 2^63 − 1 is paid as
  ceil(v / (2^63 − 1)) notes (MintNoteSplit, at most 128) sharing one pc
  and ciphertext (§5). x/dex refuses at start a leg above 32 × (2^63 − 1)
  (dex 1101, "the most one withdrawal pays as notes"), and every client
  refuses the same bound, floor(shares × reserve / total) at the current
  reserves, before proving.
- **Note swaps** (MsgNoteSwap) through the ERTH hub; the output is minted
  to us (or to another address) with a v2 ciphertext.

## 17. Indexer

**[backend; wallet rules]** (backend README "URL scheme for wallets").

1. `GET /privacy/status` → `chain_id`, `genesis` (16 hex), `base`
   (`/privacy/<chain_id>/<genesis>`, null until the indexer met its
   chain), `halted` (non-null: the indexer stopped; the wallet refuses to
   sync). A non-null `base` is accepted only if it is byte for byte
   `/privacy/` + chain_id + `/` + genesis, with chain_id the wallet's own
   (`[A-Za-z0-9][A-Za-z0-9._-]{0,63}`) and genesis `[0-9a-f]{16}`, both as
   the same status names them; anything else (a host, `//`, `@`, a scheme,
   `..`, a query, another chain) is refused before any stream request, and
   every request URL keeps the indexer's own scheme, host and port. A
   status whose `chain_id` is null or another chain's is refused.
2. The store records (chain_id, genesis). If the status names another
   genesis for the same chain id (a relaunch), the wallet first asks the
   LCD: `GET /cosmos/base/tendermint/v1beta1/node_info`
   (`default_node_info.network` must be the chain id) and `GET
   /cosmos/base/tendermint/v1beta1/blocks/1` (the first 16 lowercase hex
   digits of `block_id.hash` must be the status's genesis). Only a
   confirmed switch wipes the local trees, notes, cursors, records and the
   old chain's bookkeeping (claimed days, caretaker split, handle); it
   keeps the identity record (with its passport nullifier), the pending
   registration and the owner-tag counters, and the identity's leaf is
   re-verified against the resynced tree (shown as not live if it does not
   match; the record is never dropped). An unconfirmed switch (the LCD says
   otherwise, or cannot say) wipes nothing, syncs nothing and is shown as
   unverified. A first sync goes ahead when the LCD cannot say, never when
   it contradicts the status. A store with no genesis recorded keeps its
   identity record when the genesis is first recorded.
3. Streams the wallet reads, under `base`:

       GET {base}/notes?from_pos=&limit=               format 3 (below)
       GET {base}/nullifiers?from_height=&limit=       blocks [[height, [nf, …]], …]
       GET {base}/identity?from_index=&limit=          leaves [index, height, leaf, zeroed_height, time?]; size
       GET {base}/identity/zeroed?from_height=&limit=  blocks [[height, [index, …]], …]
       GET {base}/roots/latest                         {note, identity, stake: {root, tree_size, height, time}}, synced_height
       GET {base}/stake/notes?from_pos=&limit=         notes [position, height, cm, ciphertext]
       GET {base}/stake/nullifiers?from_height=&limit= blocks [[height, [nf, …]], …]
       GET {base}/stake/nullifier-tree?from_index=&limit=  nullifiers [index, nullifier, height]; size, next_index
       GET {base}/debt_rows?from_index=&limit=         rows [index, key, retained, height, updated_height]; size, root
       GET {base}/handles?from_index=&limit=           handles [handle, address, status, expires_at, renewal_until, owner]; height, size, last_page

   Position and height pages carry `next_pos` / `next_index` /
   `next_height`, `complete` and `synced_height`.

   **Notes format 3** (backend README "Note stream format 3"). Every
   `/notes` page has `"format": 3` and `"fields": ["position", "height",
   "cm", "ciphertext", "amount", "owner_pk", "rho", "rcm", "cv", "out_ciphertext"]`;
   the wallet reads columns by name and refuses a page of any other format or one
   missing a column. Bundle outputs carry `cv` (64-byte hex) and optional 80-byte
   `out_ciphertext` so senders can recover outgoing notes via their `ovk`. Three kinds of row: a bundle output (`amount` null,
   `ciphertext` set); a minted or shielded note (`amount` and `ciphertext`
   set); an open note (`ciphertext` null; `amount`, `owner_pk`, `rho`, `rcm`
   set, hex). A row with part of an opening, an opening beside a
   ciphertext, or an open row without an amount is refused (the page is
   inconsistent). Matching is local over the whole stream; no request ever
   names an owner_pk. A public amount is `<digits><denom>` with the denom
   matching the SDK rule `[a-zA-Z][a-zA-Z0-9/:._-]{2,127}` and never
   starting `asset/`; anything else and the row is not opened against it.

4. **Transport.** A 404 means the base moved: re-read the status and retry
   once. Response bodies are capped (8 MiB decompressed) and nested at most
   64 arrays/objects deep, checked before parsing; a redirect is never
   followed (a 3xx is an error), for the LCD as for the indexer. A 503 (the
   indexer's in-flight cap) or 429 is retried after max(Retry-After,
   2^(attempt − 1) s), at most 30 s, four times, then the sync fails.
5. **Paging rule.** `limit` is 100 or 1000 (the wallet always asks 1000); a
   position or index cursor (`notes`, `identity`, `stake/notes`,
   `stake/nullifier-tree`, `debt_rows`, `handles`) is a multiple of the
   limit and page k is exactly [k·limit, (k+1)·limit). The wallet asks for
   the page holding its cursor, `from = next − next % limit`, and drops the
   rows it holds (a held note or stake note row must be the leaf held, else
   inconsistent); a full page is followed by the next, a short one is the
   tip. A position page carries at most `limit` rows, must name `next_pos` =
   from + rows, and one marked complete must carry rows. A height page
   (nullifiers, identity/zeroed, stake/nullifiers) keeps a free
   `from_height`, never splits a block (so it may exceed the limit by one
   block; at most 5000 rows), never names a `next_height` below its
   `from_height` (nor equal to it when complete), and holds no earlier
   height. Anything else is inconsistent (the wallet starts over once, then
   stops). One sync, its retries included, gives up after 10 minutes.
6. **Heights bounded by the chain.** Every height an indexer page names (a
   row's height or zeroed_height, `synced_height`, `next_height` − 1, every
   `/roots/latest` height) must be at most the LCD's latest height + 10
   (read again once when exceeded); past it the page is inconsistent and
   nothing from it is kept. An identity row's `time` is a block time of
   this chain or the page is inconsistent: at least 1,735,689,600
   (2025-01-01) and at most the LCD tip's block time + 3600 s.

## 18. Verification against the chain

**What is trusted.** The operator runs both the indexer (api.erth.network)
and the LCD (lcd.erth.network); the wallet has no light client and does not
check consensus signatures, so the LCD is trusted for chain state. The
checks below make sure a compromised or broken *indexer* alone cannot make
the wallet build on, or show as verified, trees the chain does not have; an
operator controlling both could still lie consistently (it could not forge
spends: every proof is checked by the validators).

**Who sees the wallet's requests.** The wallet's chain reads include its own
transparent address (balances, a validator operator's self-bond, its tx
search), and its private txs are simulated and broadcast through the same
node, from the same IP, in the same session. Whoever runs that node, or
holds its access logs, could tie the two. The defence is operational, not in
the request pattern: Earth's node keeps no request logs, and Settings →
Network points an install at the user's own node (`NodeConfig.kt` /
`NodeSettings.swift`), through which every chain query and broadcast then
goes. Such a node needs both its LCD and its CometBFT RPC, and is saved only
when its chain id is the live one; the sha256 of the genesis its RPC serves
(`/genesis_chunked`, the base64 chunks decoded and concatenated) is the live
chain's (`EARTH_GENESIS_SHA256` / `Constants.genesisSHA256`, set at the
genesis ceremony); its LCD and RPC hold the same block at the lower of
their two latest heights; and the latest block of each is at most 10
minutes old. The genesis check works on a state-synced or pruned node,
which keeps its genesis but not block 1. The pin is not genesis.json's
sha256: CometBFT v0.38 serves its own re-encoding of the genesis doc, so
it is computed from the file with `tools/genesishash` (which prints both). Over plain http (a node on the
phone or the LAN) a handle payment or referral also needs the backend's
directory, read over https, to agree with the node's: the node's pages alone
never resolve one. The backend (indexer, handle directory, gas grant, fetched circuits)
is not a node and stays at api.erth.network; it never learns the
transparent address (the indexer streams are whole-chain, the gas grant
body carries neither address).

**Sync generations.** Before a sync's first request the wallet bumps its
sync generation, clears "verified" and persists both; only the root checks
at the end of that same sync mark that generation verified. Every private
tx needs the latest generation verified.

After each sync the wallet checks every local root against the LCD:

- **Note tree:** `GET /earth/shielded/v1/roots/{root hex}`. A record whose
  `tree_size` differs from the local size is a mismatch. No record, or
  `valid` false, is **unverified, not a mismatch** (x/shielded prunes roots
  after its window, 14 days). The record's `height` must be the indexer's
  `roots/latest.note.height`, else unverified.
- **Identity tree:** `GET /earth/personhood/v1/identity_tree` at height H
  (header `x-cosmos-block-height`, H = the indexer's
  `roots/latest.identity.height`) must give `size` = local size and
  `latest_root` = local root.
- **Stake tree:** `GET /earth/shieldedstaking/v1/stake_tree` at the
  indexer's stake root height likewise (an empty tree: size 0, root empty).
- **Pinned heights.** A tree read counts as pinned only if the response's
  `x-cosmos-block-height` echoes exactly H. A pinned read that differs is a
  mismatch. If H is unavailable or another height is echoed, the latest
  state is read instead (marked unpinned); an unpinned read verifies equal
  trees and otherwise leaves the roots unverified, never a mismatch.
- **The indexer's claimed height.** `GET /earth/shielded/v1/tree` at the
  indexer's `roots/latest.synced_height` (pinned) must hold exactly the
  local note tree's size; unverified otherwise; an unpinned read is not used.
- **Nullifier sample.** Up to 4 pool and 4 stake nullifiers, drawn
  uniformly (reservoir) from everything the nullifier streams delivered in
  this sync, are asked of `GET /earth/shielded/v1/nullifiers/{hex}` and
  `GET /earth/shieldedstaking/v1/stake_nullifiers/{hex}`; one the chain says
  is not spent leaves the roots unverified. The wallet's own nullifiers are
  never in the sample.
- **Indexer behind the tip.** If the LCD's latest block
  (`/cosmos/base/tendermint/v1beta1/blocks/latest`) is more than 30 blocks
  past the indexer's synced height, the roots are unverified ("the indexer
  is N blocks behind"); an LCD that cannot say its height leaves them
  unverified.

A local tree larger than the indexer's latest, or one of the same size with
another root, is inconsistent: the wallet starts over from an empty store.
A local tree that differs from the indexer's latest is resynced once; a
mismatch wipes the synced data and is shown. Unverified roots block every
private tx and are shown next to the private balances, stake and
registration until a later sync verifies them. `verified_height` (the
indexer height of the last verified sync) is kept across resets.

Untrusted numbers from the LCD or indexer (tree sizes, params, durations,
epochs, a snapshot ahead of the local tree) are parsed bounded and refused,
never trapped on or wrapped.

## 19. Sync and restore

**One note-discovery rule.** A pool note row is ours iff: a 217-byte
ciphertext opens as v1 (cm-bound); a 177-byte one opens as v2 against the
row's public amount (rows without an amount are skipped); or it is an open
note with our owner_pk whose opening recomputes its cm. A stake note row is
ours iff its 201-byte ciphertext opens as the wallet stake note v2.
Value-0 notes are read for their memo record (§6) and dropped; a zero stake
note is dropped. Nothing else: a restore from the mnemonic alone finds
every note. A row that cannot be opened is skipped, never thrown on; a
page's rows are opened before the tree grows. Nullifiers are read up to the
height the notes reached; identity leaves are synced no higher than the
notes.

**Denoms.** A denom is learned (asset id → denom, for v1 and stake
ciphertexts) only from a note of this wallet's whose cm it reproduces, or
from the chain's asset list (`GET /earth/shielded/v1/assets`, every page, at
most 4,096 entries, each learned only if its `asset_id` is
`AssetID(denom)`), read at most once a sync and only when a note of ours
carries an id the wallet cannot resolve. The persisted `denoms` are the
denoms of the notes held (at most 4,096). A held note named `asset/<hex>`
whose id becomes known is renamed (same asset, same cm).

**State records.** Applied in note order: the newest record of each kind
sets the store's handle (or none, or moved out) and split (with its expiry,
at most now + 10 years; a split the wallet already holds keeps the chain's
own later expiry), unless a newer one was already applied (a reset keeps
that cursor, so a resync never rolls back what the wallet did since) or the
record's height is one where the wallet saw its own tx fail in its block. A
record lands with its fee bundle, so one whose msg then fails in its block
still lands; the wallet voids it when it sees the failure, and otherwise the
chain refuses what follows from it at no cost. A HOLDS record settles an
incoming move, a MOVED_OUT one an outgoing move.

**Restore of the registration.** No query names it. Each record's tag names
its identity generation (§6), and its leaves are matched with that
generation's idc, so a restore scans generations at little hashing cost
(each value-0 record note's tag is tried for generations 0 to the highest
known plus N = 8; N consecutive generations with no record end the scan,
and §13's floor never leaves a gap that long). A note of ours with a
record's magic whose tag matched none of the generations tried is
remembered (its position and the window it was tried with); once a later
record widens the window, the notes from the earliest such one up to the
cursor are fetched again, checked against the local tree, and their records
tried with the wider window (positions already applied change nothing), at
most 4 rounds a sync, so a record of a later generation seen before the
window reached it is not lost:
the newest matched record is the live identity (the wallet acts as its
generation), records whose leaves were zeroed (lapsed, switched away) still
mark their generation used, and the next registration is the lowest
generation above all of them (§13). Every tagged
registration record found keeps, as the identity stream passes them, the
identity leaves appended at its block height h (at most 64). Records are
matched only after the same sync's root checks verified the identity tree
(an unverified sync keeps the leaves for a later one). Then, once a sync,
newest record first, stopping at the newest that matched, each candidate
time is tried with every country (the hint, unknown, then every A..Z pair:
677 countries) and both predecessor_at candidates (0, or the time itself):
at most 1,354 hashes a leaf.

1. **Block time from the indexer.** activated_at is exactly the
   registration block's time; the identity rows' optional fifth column
   `time` gives it. The LCD is never asked about the registration's block
   alone.
2. **Block time from the LCD, with a cover set.** When the rows carry no
   time (or it did not match), the LCD is asked for 16 block times (`GET
   /cosmos/base/tendermint/v1beta1/blocks/{h}`, `block.header.time`, the
   header's height must be h): h and 15 other heights, in a shuffled order.
   The decoys are drawn first from a persisted uniform sample (256) of the
   identity rows' heights, then uniformly from [1, min(the synced height,
   the LCD's tip)]; never a height past the tip. The set is chosen once and
   persisted with the record (a retry asks the same set; at most 3 fetches;
   once answered, never again). Known and unmatched, the record is given up
   (EXHAUSTED). Residual: an LCD that also runs the indexer sees 16
   registration blocks asked together.
3. **Fallback (no block time at all).** built_at is searched outward (0,
   +1, −1, +2, …), the hint and unknown over [built_at − 3600, built_at +
   86400], then every other country over [built_at − 600, built_at + 3600].
   The search is resumable and bounded: the cursor and the hashes spent are
   persisted with the record, each sync spends at most 50,000 leaf hashes
   over all records, and a record that spent 8,000,000 is given up. A
   device clock off by more than the windows is only found by steps 1-2.

Every exact time tried is recorded; a time not tried before is still tried
after the record was given up, more leaves at its height reopen it, and a
store reset finds every record afresh. Times and sums are checked (no wrap,
no trap); a candidate outside the block-time range is skipped. A match gives
leaf_index, dsc_key, country, activated_at and predecessor_at: the identity
record (passport nullifier left empty; nothing needs it), marked
`verified`. A same-chain reset keeps only a verified identity record; a
match at the identity's own index replaces it. A registration whose record
note is missing cannot be restored and must register again. Every
registration on this genesis carries its record in its own tx, so that
needs an app that never wrote one: the wallet then first proves with
generation 0 and the chain refuses it as used (1130, before the proof, at
no cost). Only a structured refusal moves the floor (§13): the gas service's
kind on a first registration, or CheckTx's code over https; a simulate's
text alone does not.

## 20. Wallet behaviour

- **Nothing unasked.** The wallet broadcasts only a tx the user confirmed on
  its sheet: no automation, no background run, no follow-up tx added to a
  confirmed one (a stake that needs merging first is refused; a merge is
  its own sheet). Sync, the reminders and the payout bookkeeping send
  nothing. A chain of sheets (a switch's handle and caretaker moves, a
  stake vote's validators) raises the next sheet only after the last tx
  went through, and each is sent only on its own tap. Exceptions, each one
  confirmation that sends several txs in turn, its sheet saying how many: a
  Groundworks vote, change or stop (one restake per vintage held), a stake
  check-in (one tx per note) and a withdrawal larger than one note's worth
  (one tx per part) (§15).
- **Reminders** (Home banners and the Handle screen): "ANML ready to claim"
  when today's claim is open and not made; the caretaker vote from 30 days
  before its expires_at until 30 days after; the handle from 30 days before
  expires_at through its renewal period; a handle naming this wallet's
  address that it does not hold; the stake check-in from 30 days before the
  oldest live vintage holding this wallet's stake retires until it does
  (local: the base vintage last read and the device's month; §15), whether
  or not the identity is live. The caretaker banner opens its Govern
  screen; Renew there is one tap and its confirm sheet. Stake votes have no
  lease, so there is no Groundworks reminder. All reminder
  arithmetic saturates.
- **Saved state.** state.json is written to a temp file, fsynced and renamed
  over (iOS: atomic write); a failed save is an error, never silent. An
  unreadable state.json is an error shown to the user, never replaced by an
  empty wallet. iOS marks the privacy directory excluded from backup.
- **State at rest.** state.json is sealed (`StateSeal`, both platforms, one
  format): `{"sealed": 1, "alg": "AES-256-GCM", "kid", "nonce", "ct"}`, all
  hex, `ct` the ciphertext with its 16-byte tag appended, AAD
  `"earth/privacy-state/v1|" + walletId`, `kid` the first 8 bytes of
  SHA-256(`"earth/privacy-store/kid"` ‖ key). The key is a random 32-byte
  data key kept inside the sealed wallet vault (Android: the storage JSON's
  `data_key`; iOS: the vault payload's `dataKey`), so it opens exactly when
  the wallet does, whatever the unlock method, and survives a change of
  method. A state sealed under another `kid` (an earlier install's vault) is
  dropped, trees included, and resynced from the mnemonic; a failed tag
  under the current key is an error. Plaintext from before sealing is read
  once and sealed, and after every unlock each wallet's plaintext store on
  the install is sealed too, opened or not (Android overwrites the old file's
  blocks through a descriptor held across the rename, best effort on flash;
  iOS relies on the unlinked file's per-file key). The trees (the chain's public leaves) are not sealed.
- **Vault key derivation.** The wallet vault records how its key was
  derived (Android format 2: `kdf` = `pbkdf2-hmac-sha256`, `kdf_iterations`
  600,000; iOS format 2: `kdf` = `pbkdf2-hmac-sha512`, `rounds` 200,000).
  A vault without them is format 1, sealed at those same values; counts
  outside [100,000, 10,000,000] and newer formats are refused; a vault at
  other than the current parameters is re-sealed at them on unlock.
- **One store per wallet.** The app keeps one wallet object and one store
  per wallet per process. Lock lets go of all of them (and of their copies
  of the data key and the decrypted state); one a tx still finishing holds
  is found again (weakly) by the next unlock, never opened twice.
- **Private activity [wallet].** The activity list's private rows are
  built from the sealed state alone; a private tx is never looked up by
  hash for them (that would tell the node which txs are this wallet's), and
  a private row offers no explorer link. state.json carries `activity`
  (`PrivateActivity.kt` / `PrivateActivity.swift`):
  - `sent`: every private tx this wallet broadcast, recorded when the node
    took it (CheckTx code 0), at most 200 (settled ones dropped first):
    hash, kind (REGISTER, SWITCH, MOVE, UNSHIELD, SEND, MERGE, SWAP,
    ADD_LIQUIDITY, REMOVE_LIQUIDITY, STAKE, UNSTAKE, REDELEGATE, RESTAKE,
    VOTE, CARETAKER, CLAIM_ANML, HANDLE, CONTRACT), identity generation,
    counterparty where the wallet knows it (a handle, its new identity, a
    validator, a proposal), fee, submitted_at (wallet clock), outs and ins
    (per denom: the notes and stake notes it spends less its outputs back to
    this wallet, the fee taken off uerth), `change` and `receives` (rho hex
    of its own outputs, and of the notes the chain mints to it in the same
    tx), `spent` (nullifier hex), and once known height, block time and
    failure. A CheckTx refusal drops the record. It is in a block when the
    broadcast's own wait says so, when a check the wallet already makes
    (the pending registration, moves, undelegations, stake votes) reads it,
    or when sync holds one of its nullifiers or outputs (the lowest
    height); failed when the wait or those checks say so, or when
    releasing its pending marks (§11: the chain says it is missing or
    failed). A tx whose wait timed out and that failed in its block still
    spends its fee bundle (§6), so sync alone shows it as in its block.
  - `expected`: rho hex → kind of a note the chain mints to this wallet
    later (GAS_GRANT for `pc_gas`, UNBONDING_PAYOUT, LP_PAYOUT for a
    withdrawal's legs, SHIELD for a MsgShield's own note), at most 256.
  - `clock`: (height, block time) of the LCD tip each sync reads anyway,
    ascending, thinned to 32; a received note's time is interpolated from
    it (and from registration records' block times), else extrapolated at
    6 s a block, and shown as approximate.
  Each pool note also keeps `origin` (`v1` bundle output, `v2` chain mint,
  `open` referral note; absent on notes synced before). Rows: a sent tx
  shows what it moved plus the notes minted for it (its change never
  shows); a note no record or expectation names is a received row, labelled
  by its expectation, else REGISTRATION_REWARD (a v2 note at the height of
  this wallet's registration record), REFERRAL (open), FROM_EARTH (v2), or
  RECEIVED (v1, or no origin). A restored wallet has no `sent` for its past:
  its spent notes no record names are grouped by spent height into one
  INFERRED row ("Private transaction") each, net of the notes made for it at
  that height, REGISTER when a registration record sits at that height; no
  kind or counterparty is guessed. A same-chain reset keeps `activity` (the
  resync folds the notes in again); a relaunch (§17) drops it; it goes with
  the store (below).
- **Forgetting a wallet** deletes its `privacy/<id>/` directory (notes,
  identity, records, trees): every file overwritten with zeros, synced, then
  unlinked. Android offers it as Settings → "Forget private data"; iOS on
  forgetting the wallet.
- **PIN change (Android)** needs a fresh unlock with the current secret
  (counted against the unlock backoff).
- **Logs.** Proof timings are logged in debug builds only.
- **Chain errors** are explained in plain words (`ChainErrors`, matched by
  codespace and code), among them the no-cost ante refusals:
  shieldedstaking 1103 (a delegation or move quote the rate outran), 1120
  (a move_time too old), 1113 (a stale clear_before), shielded 1103 ("pick a
  newer anchor"), and the predecessor bound (§14).

## 21. Off-device parity

`WalletFlowTest` / `WalletFlowTests` drive two wallets against an in-memory
chain (FakeChain: real binding-signature checks, the stake and debt trees,
the fee, ciphertext, canonical-bytes, gas-limit (≤ 5× used) and
send-disabled rules, handles, leases, moves, predecessors). With
`PRIVACY_TOML_OUT=<dir>` every witness is written as Prover.toml, and
`nargo execute` (1.0.0-beta.22) on circuits/action, stake, membership and
vote accepts all of them. ProverGate
(`PRIVACY_TOML_DIR`) proves and verifies every stake and vote witness of both
platforms with VKs equal to the chain's genesis keys. Suites: `StakeVoteFlowTest`
(concurrent proposals, refusals, restored wallets learning votes, the
snapshot nullifier tree, the weight rule), `StakeTest` / `StakeNoteTests`
(stake note v2, moves, debt tree, clear_before), `HandlesTest`,
`LeaseBoundsTest`, `NoteDiscoveryTest`, `UnstakeTest`, `SyncTest`,
`RestoreTest`, `IdentityGenerationsTest` (generation goldens, re-entry
after a lapse, a fresh identity in the same wallet, the 1130 floor, restore
scanning, moves within a wallet), `WalletFlowTest` and their iOS
counterparts.
