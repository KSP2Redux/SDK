using System.Collections.Generic;
using KSP;
using KSP.Rendering.Planets;
using Ksp2UnityTools.Editor.PlanetAuthoring.Inspectors;
using Ksp2UnityTools.Editor.PlanetAuthoring.Tools;
using UnityEditor;
using UnityEngine;
using Ksp2UnityTools.Editor.Validation;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Validation.Validators.Surface
{
    /// <summary>
    /// Reports assigned tiles muted by their controls or excluded by the terrain's height range.
    /// </summary>
    public sealed class LayerReachabilityValidator : IPlanetValidator
    {
        /// <summary>
        /// Stable code identifying issues emitted by this validator.
        /// </summary>
        public const string Code = "LAYER_UNREACHABLE";

        internal const string MUTED = "LAYER_MUTED";

        /// <inheritdoc />
        public BodyClassFlags AppliesTo => BodyClassFlags.SolidSurface;

        /// <inheritdoc />
        public IEnumerable<ValidationIssue> Validate(CoreCelestialBodyData body)
        {
            if (body == null || body.Data == null)
                yield break;

            PQSData data = BodyResolver.FindEditableData(body);
            Material material = data != null ? data.materialSettings?.surfaceMaterial : null;
            if (material == null)
                yield break;

            // The shader gates on metres above the base sphere. Recorded bounds are relative to sea level.
            double offset = body.Data.oceanAltitude;
            foreach (ValidationIssue issue in ValidateLayers(material, body.Data.MinTerrainHeight + offset, body.Data.MaxTerrainHeight + offset,
                         () => BodyResolver.CanEditSurface(body, data, material)))
            {
                yield return issue;
            }
        }

        internal static IEnumerable<ValidationIssue> ValidateLayers(Material material, double minTerrain, double maxTerrain,
            System.Func<bool> canEdit = null)
        {
            foreach (string channel in PlanetAuthoringNaming.BiomeChannels)
            {
                if (!material.HasVector($"_SmallBiome{channel}"))
                    continue;

                Vector4 slices = material.GetVector($"_SmallBiome{channel}");
                Vector4 heightEnabled = material.GetVector($"_SmallBiomeHeightEnable{channel}");
                Vector4 slopeEnabled = material.GetVector($"_SmallBiomeSlopeEnable{channel}");
                for (int layer = 0; layer < 4; layer++)
                {
                    if (slices[layer] < 0f)
                        continue;

                    if (SmallLayerMaterialCompiler.IsMuted(material, channel, layer))
                    {
                        int index = layer;
                        yield return new ValidationIssue(MUTED, ValidationSeverity.Warning,
                            $"Biome {channel}, layer {layer + 1} has a tile but is disabled or has zero weight. Enable it if it should be visible.",
                            new[] { new ValidationFix("Enable layer", () =>
                            {
                                if (canEdit == null || canEdit())
                                {
                                    EnableLayer(material, channel, index);
                                }
                            }) });
                        continue;
                    }

                    // The local and scaled shaders suppress an empty slope window even at zero slope.
                    if (slopeEnabled[layer] != 0f)
                    {
                        Vector4 slope = material.GetVector($"_SmallBiome{channel}SlopeParams{layer + 1}");
                        if (slope.x == 0f && slope.y == 0f)
                        {
                            yield return new ValidationIssue(Code, ValidationSeverity.Warning,
                                $"Biome {channel}, layer {layer + 1} has an empty slope window. Set a slope range or disable the slope filter.");
                            continue;
                        }
                    }

                    // A partial enable fades the layer but still contributes outside the window.
                    if (heightEnabled[layer] < 1f || maxTerrain <= minTerrain)
                        continue;

                    // The third component is the lower ramp. The fourth only extends the upper edge.
                    Vector4 height = material.GetVector($"_SmallBiome{channel}HeightParams{layer + 1}");
                    float low = height.x - Mathf.Max(0f, height.z);
                    float high = height.x + Mathf.Max(0f, height.y) + Mathf.Max(0f, height.w);
                    if (high < minTerrain || low > maxTerrain)
                    {
                        yield return new ValidationIssue(Code, ValidationSeverity.Warning,
                            $"Biome {channel}, layer {layer + 1} has a height window of [{low:0.#}, {high:0.#}] m outside the recorded terrain range " +
                            $"[{minTerrain:0.#}, {maxTerrain:0.#}] m above the base sphere. Check the saved bounds and any runtime patches before changing the layer.");
                    }
                }
            }
        }

        private static void EnableLayer(Material material, string channel, int layer)
        {
            if (material == null || !SmallLayerMaterialCompiler.IsMuted(material, channel, layer))
                return;

            Undo.RecordObject(material, "Enable small biome layer");
            Vector4 enabled = material.GetVector($"_SmallEnable{channel}");
            Vector4 weights = material.GetVector($"_SmallHeightWeight{channel}");
            enabled[layer] = 1f;
            if (weights[layer] <= 0f)
            {
                weights[layer] = 1f;
            }
            material.SetVector($"_SmallEnable{channel}", enabled);
            material.SetVector($"_SmallHeightWeight{channel}", weights);
            if (SmallLayerMaterialCompiler.IsMuted(material, channel, layer))
            {
                material.SetVector($"_SmallSubzoneWeight{channel}{layer + 1}", Vector4.one);
            }
            EditorUtility.SetDirty(material);
        }
    }
}
