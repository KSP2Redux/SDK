#ifndef KSP2_LIGHTING_COMPATIBILITY_INCLUDED
#define KSP2_LIGHTING_COMPATIBILITY_INCLUDED

// Unity 7 URP sets SupportedRenderingFeatures.active.divideBakedOutputByPI = false.
// Custom KSP2 diffuse lighting consumes SH without URP's BRDFData INV_PI factor.
float3 KSP2_LegacyDiffuseSH(float3 irradiance)
{
#if UNITY_VERSION >= 70000000
    return irradiance * 0.3183098861837907;
#else
    return irradiance;
#endif
}

// Only overload when Unity maps half to a type distinct from float.
#if REAL_IS_HALF || defined(UNITY_DEVICE_SUPPORTS_NATIVE_16BIT)
half3 KSP2_LegacyDiffuseSH(half3 irradiance)
{
#if UNITY_VERSION >= 70000000
    return irradiance * half(0.3183098861837907);
#else
    return irradiance;
#endif
}
#endif

#endif // KSP2_LIGHTING_COMPATIBILITY_INCLUDED
