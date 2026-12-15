# OpenMLS 0.8.1 state fixtures

Made on 2026-12-15 with the `yappa_mls` bridge while it still pinned OpenMLS
0.8.1, so tests can prove that later OpenMLS versions keep loading what
existing installs already saved.

- `alice.state`, `bob.state`: `MlsDevice::export_encrypted_state` output for
  the devices `s|alice|d` and `s|bob|d`, wrapping key `[9u8; 32]`, contexts
  `alice` and `bob`. Both are members of group `yappa-text-v1|server|interop`
  at epoch 1.
- `alice-to-bob.wire`: an application message from Alice at epoch 1 with the
  plaintext `sent by 0.8.1`, not yet read by Bob.

These are test-only keys. Never replace them with real user state.
