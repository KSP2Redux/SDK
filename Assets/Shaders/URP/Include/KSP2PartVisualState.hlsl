#ifndef KSP2_PART_VISUAL_STATE_INCLUDED
#define KSP2_PART_VISUAL_STATE_INCLUDED

// Keep the 64-byte layout and handle tag in step with PartVisualRegistry.cs.
#define KSP2_PART_HANDLE_MASK 0xFFFF0000u
#define KSP2_PART_HANDLE_TAG  0xB29D0000u
#define KSP2_PART_PAINT       1u
#define KSP2_PART_EMISSION    2u
// pad0 holds the reentry glow intensity as float bits while this is set.
#define KSP2_PART_GLOW        4u

struct PartVisualState
{
    float4 paintB;
    float4 paintA;
    float4 emissionColor;
    uint flags;
    uint pad0;
    uint pad1;
    uint pad2;
};

StructuredBuffer<PartVisualState> _Ksp2PartVisualStates;
uint _Ksp2PartVisualStateCount;

void KSP2_ApplyPartVisualStateWithHandle(inout float4 paintB, inout float4 paintA, inout float4 emissionColor, uint handle)
{
    uint slot = handle & ~KSP2_PART_HANDLE_MASK;
    // Zero and unrelated renderer user values never read the buffer.
    UNITY_BRANCH
    if ((handle & KSP2_PART_HANDLE_MASK) != KSP2_PART_HANDLE_TAG || slot == 0u || slot >= _Ksp2PartVisualStateCount)
        return;

    PartVisualState state = _Ksp2PartVisualStates[slot];
    if ((state.flags & KSP2_PART_PAINT) != 0u)
    {
        paintB = state.paintB;
        paintA = state.paintA;
    }
    if ((state.flags & KSP2_PART_EMISSION) != 0u)
        emissionColor = state.emissionColor;
}

void KSP2_ApplyPartVisualState(inout float4 paintB, inout float4 paintA, inout float4 emissionColor)
{
    KSP2_ApplyPartVisualStateWithHandle(paintB, paintA, emissionColor, unity_RendererUserValue);
}

// True when this renderer's reentry glow comes from its record and the per-vessel glow globals rather than from
// the material property block.
bool KSP2_TryGetPartGlowWithHandle(uint handle, out float intensity)
{
    intensity = 0.0;
    uint slot = handle & ~KSP2_PART_HANDLE_MASK;
    UNITY_BRANCH
    if ((handle & KSP2_PART_HANDLE_MASK) != KSP2_PART_HANDLE_TAG || slot == 0u || slot >= _Ksp2PartVisualStateCount)
        return false;

    PartVisualState state = _Ksp2PartVisualStates[slot];
    if ((state.flags & KSP2_PART_GLOW) == 0u)
        return false;

    intensity = asfloat(state.pad0);
    return true;
}

bool KSP2_TryGetPartGlow(out float intensity)
{
    return KSP2_TryGetPartGlowWithHandle(unity_RendererUserValue, intensity);
}

#endif
