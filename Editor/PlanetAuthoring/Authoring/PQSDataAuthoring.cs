using KSP.Rendering.Planets;
using UnityEngine;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Authoring
{
    /// <summary>
    /// Editor-only sidecar for a <see cref="PQSData" /> asset, holding the per-(biome, layer) small-tile sources and per-biome subzone-tier normal sources that the surface inspector edits and the texture packer reads.
    /// </summary>
    /// <remarks>
    /// Lives as a standalone <c>.asset</c> in the owning body's <c>Data/</c> folder, resolved by
    /// <see cref="AuthoringSidecars" />. Source textures live here so the runtime PQSData asset
    /// doesn't pull them into the addressables bundle (only the packed Texture2DArray subassets do).
    /// </remarks>
    public class PQSDataAuthoring : ScriptableObject
    {
        /// <summary>
        /// Per-biome (R, G, B, A) source normal textures for subzone tier 1.
        /// </summary>
        public Texture2D[] subzone1Normals = new Texture2D[4];

        /// <summary>
        /// Per-biome (R, G, B, A) source normal textures for subzone tier 2.
        /// </summary>
        public Texture2D[] subzone2Normals = new Texture2D[4];

        /// <summary>
        /// Per-biome (R, G, B, A) source normal textures for subzone tier 3.
        /// </summary>
        /// <remarks>
        /// Packed into the surface material's _SubZonesNormalTextureArray subasset by Texture2DArrayPacker.
        /// </remarks>
        public Texture2D[] subzone3Normals = new Texture2D[4];

        /// <summary>
        /// Per-biome (R, G, B, A) source normal textures for subzone tier 4.
        /// </summary>
        /// <remarks>
        /// Packed into the surface material's _SubZonesNormalTextureArray subasset by Texture2DArrayPacker.
        /// </remarks>
        public Texture2D[] subzone4Normals = new Texture2D[4];

        /// <summary>
        /// True once this sidecar has supplied the complete set of packed subzone normals.
        /// An empty replacement sidecar cannot safely remove the previous array's slices.
        /// </summary>
        [HideInInspector] public bool HasPackedSubzoneNormals;

        /// <summary>
        /// Per-(biome, layer) small-layer slots holding the optional <see cref="SmallLayerMaterial" /> reference plus per-field override toggles and values, indexed by [biome * 4 + layer].
        /// </summary>
        /// <remarks>
        /// Each slot's effective textures and numeric values are pushed into the surface material
        /// by <c>SmallLayerMaterialCompiler.Compile</c>. Per-body parameters (height/slope windows,
        /// gradience weights, master weight, distance resample tier, subzone overrides) are not
        /// stored here - they live on the body's surface Material as before.
        /// </remarks>
        public SmallLayerSlot[] smallLayerSlots = new SmallLayerSlot[16];

        /// <summary>
        /// Optional 4096 by 4096 linear R16 biome source with one packed type and color index per subcell.
        /// </summary>
        /// <remarks>
        /// A zero word leaves the subcell uncovered. Otherwise bit 15 is set, bits 0 through 4
        /// hold the biome type, and bits 5 through 10 hold the color index.
        /// </remarks>
        public Texture2D BiomeLookupSource;

        /// <summary>
        /// Existing biome lookup asset to update in place when it is also assigned to the owning PQSData.
        /// </summary>
        public BiomeLookupHashTable BiomeLookupBakeTarget;

        /// <summary>
        /// Per-channel KSP2BiomeType assignments consumed by the biome lookup baker.
        /// </summary>
        /// <remarks>
        /// The baker walks _BiomeMaskTex, picks the dominant R/G/B/A channel per cell, and looks up the assigned KSP2BiomeType here. With subzones disabled only this mapping is read.
        /// </remarks>
        public PQSData.KSP2BiomeType[] biomeChannelMapping = new PQSData.KSP2BiomeType[4];

        /// <summary>
        /// Per-(biome, subzone) KSP2BiomeType overrides applied when SUB_ZONES_ENABLED is on, indexed by [biomeChannel * 4 + subzoneChannel].
        /// </summary>
        /// <remarks>
        /// NONE means "inherit the row's <see cref="biomeChannelMapping" /> entry" so artists only fill the cells where a subzone genuinely changes the type.
        /// </remarks>
        public PQSData.KSP2BiomeType[] biomeSubzoneMapping = new PQSData.KSP2BiomeType[16];

        /// <summary>
        /// Stamped by Texture2DArrayPacker.RepackSmallTiles after a successful pack, read by the bake-drift validator.
        /// </summary>
        public string LastSmallTilesPackFingerprint = string.Empty;

        /// <summary>
        /// Surface distance in meters that one scaled-space bake pixel is treated as spanning east to west.
        /// </summary>
        /// <remarks>
        /// Zero selects <see cref="Tools.AnalyticScaledSpaceSampler.DefaultArcPerPixelMeters" />. North to south a
        /// pixel spans half this, as the square bake covers 180 degrees of latitude against 360 of longitude. A gradient
        /// gain rather than a measured arc length, per body because the useful value varies hugely with radius.
        /// Lower reads as steeper terrain.
        /// </remarks>
        public float ScaledBakeArcPerPixelMeters;

        /// <summary>
        /// Stamped by <see cref="Tools.BodySurfaceBakerOperation" /> after a successful bake, read by the surface-bake-drift validator.
        /// </summary>
        /// <remarks>
        /// Covers the inputs that feed the gradience bake and the scaled-space bake (per-biome raw
        /// heightmaps + their height scales + body radius + <see cref="ScaledBakeArcPerPixelMeters" />).
        /// A mismatch means the artist edited an input since the last bake, so the gradience and
        /// scaled-space outputs sampled by the surface shader are stale.
        /// </remarks>
        public string LastSurfaceBakeFingerprint = string.Empty;
    }
}
