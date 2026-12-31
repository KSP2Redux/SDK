using System.Collections.Generic;
using KSP;
using KSP.Rendering;
using KSP.Sim.Definitions;
using Ksp2UnityTools.Editor.PlanetAuthoring.Authoring;
using Ksp2UnityTools.Editor.Validation;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Validation.Validators.Star
{
    /// <summary>
    /// Checks the data the game uses to create a star's directional lights and its flare.
    /// </summary>
    public sealed class StarNoLightSourceValidator : IPlanetValidator
    {
        /// <summary>Stable code identifying issues emitted by this validator.</summary>
        public const string Code = "STAR_NO_LIGHT_SOURCE";

        /// <inheritdoc />
        public BodyClassFlags AppliesTo => BodyClassFlags.Star;

        /// <inheritdoc />
        public IEnumerable<ValidationIssue> Validate(CoreCelestialBodyData body)
        {
            if (body == null || body.Data?.isStar != true)
                yield break;

            string name = body.Data.bodyName;
            if (body.Data.SphereOfInfluenceCalculationType == (int)SphereOfInfluenceCalculationType.ChildOfBody &&
                AuthoringSidecars.FindOrbit(body.gameObject) is { HasParent: false })
                yield return new ValidationIssue("STAR_PARENT_SOI", ValidationSeverity.Error,
                    $"Star '{name}' has no parent orbit. Choose Child of Galactic Origin or a fixed sphere of influence.");

            var lighting = body.GetComponent<CelestialBodyLighting>();
            CelestialBodyLightingData data = lighting != null ? lighting.Data : null;
            if (data == null || data.lightFalloffCurve == null || data.lightFalloffCurve.length == 0 ||
                data.intensityAtPeriapsis <= 0 || data.lightFalloffDistance <= 0)
            {
                yield return new ValidationIssue(Code, ValidationSeverity.Error,
                    $"Star '{name}' needs Celestial Body Lighting on its scaled root with positive intensity, a falloff distance and a light curve.");
            }

            var lens = body.GetComponent<CelestialBodyLensFlare>();
            if (lens == null || lens.flare == null || !lens.flare.transform.IsChildOf(body.transform))
            {
                yield return new ValidationIssue("STAR_MISSING_FLARE", ValidationSeverity.Warning,
                    $"For a visible flare on '{name}', add Celestial Body Lens Flare to the scaled root and assign this star's own ProFlare child.");
                yield break;
            }

            ProFlare flare = lens.flare;
            if (flare._Atlas == null || flare._Atlas.texture == null || flare.Elements.Count == 0 ||
                flare.Elements.Exists(element => element == null || element.elementTextureID < 0 ||
                    element.elementTextureID >= flare._Atlas.elementsList.Count))
            {
                yield return new ValidationIssue("STAR_INVALID_FLARE", ValidationSeverity.Error,
                    $"Assign a flare atlas with a texture on '{name}' and choose a valid sprite for every element.");
            }

            if (flare.useMaxDistance || lens.flareFalloffCurve == null || lens.flareFalloffCurve.length == 0 ||
                lens.flightFalloffDistance <= 0 || lens.flightMaxScale <= 0)
                yield return new ValidationIssue("STAR_INVALID_FLARE", ValidationSeverity.Warning,
                    $"Set a flare falloff curve, positive flight distance and maximum scale on '{name}'. Turn off Use Max Distance.");
        }
    }
}
