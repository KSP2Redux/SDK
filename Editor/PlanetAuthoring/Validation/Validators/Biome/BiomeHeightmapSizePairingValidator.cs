using System.Collections.Generic;
using KSP;
using KSP.Rendering.Planets;
using Ksp2UnityTools.Editor.PlanetAuthoring.Tools;
using UnityEngine;
using Ksp2UnityTools.Editor.Validation;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Validation.Validators.Biome
{
    /// <summary>
    /// Warns when the biome mask and global heightmap have different resolutions.
    /// </summary>
    /// <remarks>
    /// PQS samples both maps at corresponding UVs. Different resolutions can be intentional.
    /// </remarks>
    public sealed class BiomeHeightmapSizePairingValidator : IPlanetValidator
    {
        /// <summary>Stable code identifying issues emitted by this validator.</summary>
        public const string Code = "BIOME_HEIGHTMAP_SIZE_MISMATCH";

        /// <inheritdoc />
        public IEnumerable<ValidationIssue> Validate(CoreCelestialBodyData body)
        {
            if (body?.Core?.data == null || !body.Core.data.hasSolidSurface)
                yield break;
            PQSData pqsData = PlanetAuthoringSession.AuthoredData(BodyResolver.FindPqsIncludingAsset(body));
            if (pqsData == null || pqsData.heightMapInfo == null)
                yield break;
            Texture2D height = pqsData.heightMapInfo.globalHeightMap;
            Texture2D mask = pqsData.heightMapInfo.mask;
            if (height == null || mask == null)
                yield break;
            if (height.width == mask.width && height.height == mask.height)
                yield break;

            string message = $"The biome mask ({mask.width}x{mask.height}) and heightmap ({height.width}x{height.height}) have different resolutions. Verify that their UV layouts and biome boundaries line up. Different resolutions are valid when aligned.";
            yield return new ValidationIssue(Code, ValidationSeverity.Warning, message);
        }
    }
}
