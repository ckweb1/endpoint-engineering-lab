# Research Artifacts

This directory preserves the investigation paths that led to the lab script. These files are evidence and diagnostic probes, not supported deployment methods.

## Expected Contents

- `Generate-PITR-PPKG.ps1` demonstrates the ICD catalog rejection of the Recovery node.
- `Test-PITR-WmiBridgeHack.ps1` reversibly tests synthetic WMI Bridge mappings; both mappings returned `WBEM_E_PROVIDER_NOT_CAPABLE`.
- `Test-PITR-InternalApi.ps1` obtains and releases internal PITR interfaces without invoking undocumented VTable methods.
- XML files capture speculative or intermediate provisioning representations.

## Safety Boundary

- Run only on disposable lab systems.
- Review every file before execution.
- WMI experiments must remove temporary classes.
- Internal API probes must remain read-only unless a separate safety review establishes signatures and rollback.
- Generated PPKGs, logs, dumps, and machine-specific exports must not be committed.

A failed path is retained when it explains an architectural boundary. It must not be presented as a working configuration method.
