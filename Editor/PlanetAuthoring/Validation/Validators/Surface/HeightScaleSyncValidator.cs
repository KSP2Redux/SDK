using System;
using System.Collections.Generic;
using KSP;
using KSP.Rendering.Planets;
using Ksp2UnityTools.Editor.PlanetAuthoring.Tools;
using UnityEditor;
using UnityEngine;
using Ksp2UnityTools.Editor.Validation;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Validation.Validators.Surface
{
    /// <summary>
    /// Warns when <c>CelestialBodyData.TerrainHeightScale</c> diverges from <c>PQSData.heightMapInfo.heightMapScale</c>.
    /// </summary>
    /// <remarks>
    /// The renderer reads <c>heightMapScale</c>. <c>TerrainHeightScale</c> on CelestialBodyData is a data copy only. Mismatch is informational, not load-bearing, but should stay in sync to avoid confusion downstream.
    /// </remarks>
    public sealed class HeightScaleSyncValidator : IPlanetValidator
    {
        /// <summary>Stable code identifying issues emitted by this validator.</summary>
        public const string Code = "HEIGHT_SCALE_MISMATCH";

        private const double Threshold = 0.0001;

        /// <inheritdoc />
        public BodyClassFlags AppliesTo => BodyClassFlags.SolidSurface;

        /// <inheritdoc />
        public IEnumerable<ValidationIssue> Validate(CoreCelestialBodyData body)
        {
            if (body == null)
                yield break;

            PQSData pqsData = PlanetAuthoringSession.AuthoredData(BodyResolver.FindPqsIncludingAsset(body));
            if (pqsData == null || pqsData.heightMapInfo == null)
                yield break;
            if (body.Core?.data == null)
                yield break;

            float pqsScale = pqsData.heightMapInfo.heightMapScale;
            double bodyScale = body.Core.data.TerrainHeightScale;
            if (Math.Abs(pqsScale - (float)bodyScale) <= Threshold)
                yield break;

            string message = $"Terrain Height Scale on CelestialBodyData ({bodyScale:0.####}) does not match heightMapScale on PQSData ({pqsScale:0.####}). The renderer reads heightMapScale. CelestialBodyData.TerrainHeightScale is a data copy only.";

            var fixes = new List<ValidationFix>
            {
                new("Copy PQSData to body", () => SyncBodyToPqsData(body, pqsData)),
            };
            string ownership = BodySurfaceBakerOperation.CheckPqsDataOwnership(body, pqsData);
            if (ownership == null)
            {
                fixes.Add(new ValidationFix("Copy body to PQSData", () => SyncPqsDataToBody(body, pqsData)));
            }
            else
            {
                message += $" {ownership}";
            }

            yield return new ValidationIssue(Code, ValidationSeverity.Warning, message, fixes);
        }

        private static void SyncBodyToPqsData(CoreCelestialBodyData body, PQSData pqsData)
        {
            if (body == null || body.Core?.data == null || pqsData == null || pqsData.heightMapInfo == null ||
                PlanetAuthoringSession.AuthoredData(BodyResolver.FindPqsIncludingAsset(body)) != pqsData)
                return;
            Undo.RecordObject(body, "Sync TerrainHeightScale");
            body.Core.data.TerrainHeightScale = pqsData.heightMapInfo.heightMapScale;
            if (PrefabUtility.IsPartOfPrefabInstance(body))
            {
                PrefabUtility.RecordPrefabInstancePropertyModifications(body);
            }
            EditorUtility.SetDirty(body);
        }

        private static void SyncPqsDataToBody(CoreCelestialBodyData body, PQSData pqsData)
        {
            if (body == null || body.Core?.data == null || pqsData == null || pqsData.heightMapInfo == null ||
                BodyResolver.FindEditableData(body) != pqsData)
                return;
            Undo.RecordObject(pqsData, "Sync heightMapScale");
            pqsData.heightMapInfo.heightMapScale = (float)body.Core.data.TerrainHeightScale;
            EditorUtility.SetDirty(pqsData);
            AssetDatabase.SaveAssetIfDirty(pqsData);
        }
    }
}
