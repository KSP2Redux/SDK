using System;
using System.Collections;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using KSP;
using KSP.Rendering.Planets;
using Ksp2UnityTools.Editor.PlanetAuthoring.Atmosphere;
using Ksp2UnityTools.Editor.PlanetAuthoring.Clouds;
using Ksp2UnityTools.Editor.PlanetAuthoring.Lighting;
using Ksp2UnityTools.Editor.PlanetAuthoring.Ocean;
using Ksp2UnityTools.Editor.PlanetAuthoring.Tools;
using Redux;
using Redux.Rendering;
using UnityEditor;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.ResourceManagement.AsyncOperations;
using UnityEngine.SceneManagement;

namespace Ksp2UnityTools.Editor.PlanetAuthoring
{
    /// <summary>
    /// Lifecycle owner for editor-mode planet preview.
    /// </summary>
    /// <remarks>
    /// One active session at a time. Hosts the PQS update tick, scene-view binding, and domain-reload teardown.
    /// </remarks>
    public class PlanetAuthoringSession
    {
        /// <summary>
        /// Classification of the body for preview purposes.
        /// </summary>
        /// <remarks>
        /// Selects between PQS-driven solid-surface preview and the scaled-space-only path used by gas giants and stars.
        /// </remarks>
        public enum BodyClass
        {
            /// <summary>Unable to classify the body (missing or invalid CoreCelestialBodyData).</summary>
            Unknown,
            /// <summary>Solid-surface body, driven by the PQS pipeline.</summary>
            SolidSurface,
            /// <summary>Gas giant, scaled-space prefab only with no PQS.</summary>
            GasGiant,
            /// <summary>Star, scaled-space prefab only with no PQS.</summary>
            Star,
        }

        /// <summary>
        /// Identifies a specific readiness failure so UI can match on identity instead of error message text.
        /// </summary>
        /// <remarks>
        /// Add new entries as new readiness checks land.
        /// </remarks>
        public enum ReadinessErrorCode
        {
            /// <summary>The body itself is missing.</summary>
            NoBody,
            /// <summary>Solid-surface body has no PQS component in its hierarchy.</summary>
            NoPqsComponent,
            /// <summary>PQS has no PQSData asset assigned.</summary>
            NoPqsData,
            /// <summary>PQSData has no surface material assigned.</summary>
            NoSurfaceMaterial,
            /// <summary>PQSData has no global height map assigned.</summary>
            NoGlobalHeightMap,
            /// <summary>PQSData has no biome mask assigned.</summary>
            NoBiomeMask,
            /// <summary>The shipped PQSGlobalSettings asset is unavailable.</summary>
            PqsGlobalSettingsUnavailable,
            /// <summary>The scene contains more than one celestial body.</summary>
            MultipleBodiesInScene,
            /// <summary>The local sphere cannot initialize without an assigned renderer.</summary>
            NoPqsRenderer,
        }

        /// <summary>
        /// One readiness failure.
        /// </summary>
        /// <remarks>
        /// Code is for UI matching. Message is for display.
        /// </remarks>
        public readonly struct ReadinessError
        {
            /// <summary>
            /// Creates a readiness error with the given code and display message.
            /// </summary>
            /// <param name="code">The error code.</param>
            /// <param name="message">The display message.</param>
            public ReadinessError(ReadinessErrorCode code, string message)
            {
                Code = code;
                Message = message;
            }

            /// <summary>
            /// Gets the readiness error code.
            /// </summary>
            public ReadinessErrorCode Code { get; }

            /// <summary>
            /// Gets the display message describing the error.
            /// </summary>
            public string Message { get; }
        }

        /// <summary>
        /// Result of <see cref="CheckReadiness" />.
        /// </summary>
        /// <remarks>
        /// Carries the body classification and any reasons the preview cannot start.
        /// </remarks>
        public readonly struct ReadinessReport
        {
            /// <summary>
            /// Creates a readiness report with the given classification and error list.
            /// </summary>
            /// <param name="bodyClass">The body classification.</param>
            /// <param name="errors">The readiness errors. Empty when ready.</param>
            public ReadinessReport(BodyClass bodyClass, IReadOnlyList<ReadinessError> errors)
            {
                Class = bodyClass;
                Errors = errors;
            }

            /// <summary>Gets the body classification.</summary>
            public BodyClass Class { get; }
            /// <summary>Gets the reasons preview cannot start, or an empty list when ready.</summary>
            public IReadOnlyList<ReadinessError> Errors { get; }
            /// <summary>Gets a value indicating whether preview can start.</summary>
            public bool IsReady => Errors.Count == 0;
        }

        // Throttle for Tick's bind/sync work only. The render pipeline runs unthrottled from
        // OnCameraPreCull, so this doesn't gate visible drawing.
        private const double TICK_INTERVAL_SECONDS = 1.0 / 30.0;

        /// <summary>
        /// Gets the currently-active session, or null if no preview is running.
        /// </summary>
        public static PlanetAuthoringSession Active { get; private set; }

        /// <summary>Gets the body this session is previewing.</summary>
        public CoreCelestialBodyData Body { get; }
        /// <summary>Gets the PQS component being driven, or null for non-solid bodies.</summary>
        public PQS Pqs { get; }
        /// <summary>Gets the body classification.</summary>
        public BodyClass Class { get; }
        /// <summary>Gets a value indicating whether the session is currently active.</summary>
        public bool IsAlive { get; private set; }
        /// <summary>Gets the SceneView camera driver bound to the PQS, or null for non-solid bodies.</summary>
        public PreviewCameraDriver CameraDriver { get; }
        /// <summary>Gets the per-session preview state readout, or null for non-solid bodies.</summary>
        public PlanetPreviewState PreviewState { get; }
        /// <summary>Gets the scatter preview driver, or null for non-solid bodies.</summary>
        /// <remarks>
        /// Non-null even when the body has no scatter system. The driver reports that case as a
        /// no-op rather than an error, since most bodies have no scatter.
        /// </remarks>
        public ScatterPreviewDriver ScatterDriver { get; }
        /// <summary>Gets the scatter preview readout, or null for non-solid bodies.</summary>
        public ScatterPreviewState ScatterState { get; }
        /// <summary>Gets the atmosphere preview driver, or null for non-solid bodies.</summary>
        /// <remarks>
        /// Non-null even when the body has no atmosphere, which it reports through its status.
        /// </remarks>
        public AtmospherePreviewDriver AtmosphereDriver { get; }
        /// <summary>Gets the volumetric cloud preview driver, or null for non-solid bodies.</summary>
        /// <remarks>
        /// Non-null even when the body has no clouds, which it reports through its status.
        /// </remarks>
        public CloudPreviewDriver CloudDriver { get; }
        /// <summary>Gets the ocean preview driver, or null for non-solid bodies.</summary>
        /// <remarks>
        /// Non-null even when the body has no ocean, which it reports through its status.
        /// </remarks>
        public OceanPreviewDriver OceanDriver { get; }
        /// <summary>Gets the driver that gives the SceneView the game's exposure and sunlight, or null for non-solid bodies.</summary>
        public GameLookPreviewDriver GameLookDriver { get; }

        /// <summary>
        /// Gets every preview driver the session runs, in attach and pump order.
        /// </summary>
        public IReadOnlyList<IPreviewDriver> Drivers => _drivers;

        private readonly List<IPreviewDriver> _drivers = new();

        private double _lastTickTime;
        private bool _hasSnapshot;
        private Quaternion _initialBodyRotation;

        // PQSRenderer.BootForEditor moves a surface material authored on a stand-in shader onto the URP port by
        // handing the PQS an unsaved copy of its PQSData. This is the asset the copy was made from.
        private PQSData _authoredData;
        private PQSData _previewData;
        private Material _authoredMaterial;
        private Material _previewMaterial;
        private int _authoredDirtyCount;

        // Asset replacement invalidates the renderer bindings. Never sync into the replacement.
        internal bool HasPreviewData => Pqs != null && _previewData != null && _authoredData != null &&
            Pqs.data == _previewData && _authoredData.materialSettings?.surfaceMaterial == _authoredMaterial &&
            _previewData.materialSettings?.surfaceMaterial == _previewMaterial;

        /// <summary>
        /// Returns the PQSData asset <paramref name="pqs" /> was authored with.
        /// </summary>
        /// <remarks>
        /// While a preview runs, <see cref="PQS.data" /> can be an unsaved copy whose surface material is on the URP
        /// port shader. Edits, sidecar lookups, bakes and validation belong on the asset, so they read it from here.
        /// </remarks>
        /// <param name="pqs">The PQS, or null.</param>
        /// <returns>The authored PQSData, or null when <paramref name="pqs" /> is null or has none.</returns>
        public static PQSData AuthoredData(PQS pqs)
        {
            if (pqs == null)
                return null;

            PlanetAuthoringSession session = Active;
            if (session == null || session.Pqs != pqs)
                return pqs.UnscaledData;

            return pqs.data == session._previewData ? session._authoredData : pqs.data;
        }

        // Whitelist of PQS fields the boot harness writes. RevertPropertyOverride at End clears
        // the resulting prefab-instance modifications, leaving user edits to other fields alone.
        // Stringly-typed because most of these fields are private. Renames silently no-op the
        // revert, so update this list whenever boot-harness mutations change.
        // Geometry-derived fields (radius math, target distance/altitude, visRad, halfChord) are
        // recomputed every Update so they are intentionally omitted.
        private static readonly string[] BootHarnessPqsFields =
        {
            "settings",
            "isAlive",
            "isStarted",
            "isSubdivisionEnabled",
            "quadAllowBuild",
            "parentSphere",
        };

        private static readonly string[] BootHarnessPqsRendererFields =
        {
            "Pqs",
            "SourceCamera",
        };

        private static void RevertBootHarnessOverrides(PQS pqs)
        {
            if (pqs == null)
                return;
            if (PrefabUtility.IsPartOfPrefabInstance(pqs))
                RevertFieldOverrides(pqs, BootHarnessPqsFields);
            if (pqs.PQSRenderer != null && PrefabUtility.IsPartOfPrefabInstance(pqs.PQSRenderer))
                RevertFieldOverrides(pqs.PQSRenderer, BootHarnessPqsRendererFields);
        }

        private static void RevertFieldOverrides(UnityEngine.Object component, string[] fields)
        {
            var so = new SerializedObject(component);
            foreach (var field in fields)
            {
                var prop = so.FindProperty(field);
                if (prop != null)
                {
                    PrefabUtility.RevertPropertyOverride(prop, InteractionMode.AutomatedAction);
                }
            }
        }

        // Clears a framing-induced prefab override on the body transform's local rotation. Mirrors
        // the End() restore path so a prior crash mid-rotation doesn't leak a non-identity rotation
        // forward into TryBootPqs's _initialBodyRotation snapshot.
        private static void RevertBodyRotationOverride(CoreCelestialBodyData body)
        {
            if (body == null)
                return;

            if (!PrefabUtility.IsPartOfPrefabInstance(body.transform))
                return;

            var so = new SerializedObject(body.transform);
            var prop = so.FindProperty("m_LocalRotation");
            if (prop != null)
            {
                PrefabUtility.RevertPropertyOverride(prop, InteractionMode.AutomatedAction);
            }
        }

        private PlanetAuthoringSession(CoreCelestialBodyData body, PQS pqs, BodyClass bodyClass)
        {
            Body = body;
            Pqs = pqs;
            Class = bodyClass;
            CameraDriver = pqs != null ? new PreviewCameraDriver(pqs) : null;
            PreviewState = pqs != null ? new PlanetPreviewState(body, pqs) : null;
            ScatterDriver = pqs != null ? new ScatterPreviewDriver(pqs) : null;
            ScatterState = ScatterDriver != null ? new ScatterPreviewState(ScatterDriver) : null;
            AtmosphereDriver = pqs != null ? new AtmospherePreviewDriver(body, pqs) : null;
            CloudDriver = pqs != null ? new CloudPreviewDriver(pqs, AtmosphereDriver) : null;
            OceanDriver = pqs != null ? new OceanPreviewDriver(body, pqs) : null;
            GameLookDriver = pqs != null ? new GameLookPreviewDriver() : null;
            // First, so the camera is in HDR and the sun at game brightness before anything draws against them.
            if (GameLookDriver != null)
            {
                _drivers.Add(GameLookDriver);
            }

            if (ScatterDriver != null)
            {
                _drivers.Add(ScatterDriver);
            }

            // Before the atmosphere and clouds, which read the water depth it renders.
            if (OceanDriver != null)
            {
                _drivers.Add(OceanDriver);
            }

            if (AtmosphereDriver != null)
            {
                _drivers.Add(AtmosphereDriver);
            }

            // After the atmosphere, which the clouds bind and composite inside.
            if (CloudDriver != null)
            {
                _drivers.Add(CloudDriver);
            }
        }

        /// <summary>
        /// Reports whether <paramref name="body" /> can start a preview session.
        /// </summary>
        /// <remarks>
        /// Validates the body hierarchy, PQSData wiring, and editor-mode availability of the global PQS settings.
        /// </remarks>
        /// <param name="body">The body to check.</param>
        /// <returns>The readiness report.</returns>
        public static ReadinessReport CheckReadiness(CoreCelestialBodyData body)
        {
            var errors = new List<ReadinessError>();

            if (body == null)
            {
                errors.Add(new ReadinessError(ReadinessErrorCode.NoBody, "No CoreCelestialBodyData provided."));
                return new ReadinessReport(BodyClass.Unknown, errors);
            }

            var bodyClass = ClassifyBody(body);

            // Sibling-scene-root authoring layout: exactly one body per authoring scene. Reject
            // scenes that contain more than one so the session doesn't silently pick the wrong one.
            var bodyNames = ListBodyNamesInScene(body);
            if (bodyNames.Count > 1)
            {
                errors.Add(new ReadinessError(ReadinessErrorCode.MultipleBodiesInScene, $"Authoring scene contains {bodyNames.Count} celestial bodies ({string.Join(", ", bodyNames)}). Authoring requires exactly one body per scene."));
            }

            if (bodyClass == BodyClass.SolidSurface)
            {
                var pqs = BodyResolver.FindPqs(body);
                if (pqs == null)
                {
                    errors.Add(new ReadinessError(ReadinessErrorCode.NoPqsComponent, "Keep one Scaled body and one Local prefab with a PQS in this authoring scene."));
                }
                else
                {
                    if (pqs.PQSRenderer == null)
                        errors.Add(new ReadinessError(ReadinessErrorCode.NoPqsRenderer, "Assign a PQSRenderer to the Local prefab before starting the preview."));
                    if (pqs.data == null)
                    {
                        errors.Add(new ReadinessError(ReadinessErrorCode.NoPqsData, "PQS has no PQSData asset assigned."));
                    }
                    else
                    {
                        if (pqs.data.materialSettings == null || pqs.data.materialSettings.surfaceMaterial == null)
                            errors.Add(new ReadinessError(ReadinessErrorCode.NoSurfaceMaterial, "PQSData has no surface material assigned."));
                        if (pqs.data.heightMapInfo == null || pqs.data.heightMapInfo.globalHeightMap == null)
                            errors.Add(new ReadinessError(ReadinessErrorCode.NoGlobalHeightMap, "PQSData has no global height map assigned."));
                        if (pqs.data.heightMapInfo != null && pqs.data.heightMapInfo.mask == null)
                            errors.Add(new ReadinessError(ReadinessErrorCode.NoBiomeMask, "PQSData has no biome mask assigned."));
                    }
                }

                if (pqs != null && pqs.settings == null && EditorPqsBootstrap.PQSGlobalSettings == null)
                    errors.Add(new ReadinessError(ReadinessErrorCode.PqsGlobalSettingsUnavailable, "PQSGlobalSettings unavailable. Run 'ThunderKit > Import Ksp2 To Editor' so the base-game catalog is registered."));
            }
            // Gas giants and stars use the scaled-space prefab path, no PQS to validate.

            return new ReadinessReport(bodyClass, errors);
        }

        private static List<string> ListBodyNamesInScene(CoreCelestialBodyData body)
        {
            var names = new List<string>();
            var scene = body.gameObject.scene;
            // Asset-context bodies (no valid scene) report a single name so the multi-body check
            // never fails on them.
            if (!scene.IsValid())
            {
                names.Add(body.name);
                return names;
            }
            foreach (var root in scene.GetRootGameObjects())
            {
                foreach (var found in root.GetComponentsInChildren<CoreCelestialBodyData>(true))
                {
                    names.Add(found.name);
                }
            }
            return names;
        }

        /// <summary>
        /// Starts a preview session for <paramref name="body" />.
        /// </summary>
        /// <remarks>
        /// Tears down any active session, validates readiness, boots the PQS pipeline against the SceneView camera, and subscribes to the per-frame render hook that drives subdivision and drawing.
        /// </remarks>
        /// <param name="body">The body to preview. The scene-instance CoreCelestialBodyData, not the prefab asset.</param>
        /// <returns>The active session, or null if readiness failed or boot threw.</returns>
        /// <exception cref="ArgumentNullException">Thrown when <paramref name="body" /> is null.</exception>
        public static PlanetAuthoringSession Begin(CoreCelestialBodyData body)
        {
            if (body == null)
                throw new ArgumentNullException(nameof(body));

            if (Active != null)
                Active.End();

            // Install Redux's Resources override and load ksp2.catalog so base-game Resources.Load
            // resolves outside of play mode. Idempotent.
            ReduxAssets.ConfigureEditorAssets();
            LoadReduxComputeShaders();

            var report = CheckReadiness(body);
            if (!report.IsReady)
            {
                ShowReadinessFailure(body, report);
                return null;
            }

            var pqs = report.Class == BodyClass.SolidSurface
                ? BodyResolver.FindPqs(body)
                : null;

            var session = new PlanetAuthoringSession(body, pqs, report.Class);

            if (pqs != null && !session.TryBootPqs())
            {
                ShowBootFailure(body);
                return null;
            }

            // Drivers boot after the PQS, because scatter samples the terrain bridge, which in turn
            // needs a live PQS and an initialized decal controller. A driver that has nothing to do or
            // fails to boot still leaves a working terrain preview - drivers are additive and must
            // never be able to take the session down with them.
            foreach (IPreviewDriver driver in session._drivers)
            {
                driver.Attach();
            }

            session.Subscribe();
            session.IsAlive = true;
            Active = session;
            // Notify subscribers that PlanetPreviewState.Active flipped from null to non-null.
            PlanetPreviewState.RaiseActiveChanged();
            return session;
        }

        // ReduxAssets loads Redux's builds of the stock compute shaders only from its play-mode startup coroutine. The
        // stock ones carry D3D11 bytecode only, so under D3D12 an edit-mode renderer left with them finds no kernels.
        // Runs that loader here and blocks on each handle it yields, which is safe from a UI event.
        internal static void LoadReduxComputeShaders()
        {
            MethodInfo loader = typeof(ReduxAssets).GetMethod("LoadComputeShaders", BindingFlags.NonPublic | BindingFlags.Static);
            if (loader == null)
            {
                Debug.LogWarning("[PlanetAuthoringSession] ReduxAssets.LoadComputeShaders is gone, so the preview runs on the stock compute shaders.");
                return;
            }

            var steps = (IEnumerator)loader.Invoke(null, null);
            while (steps.MoveNext())
            {
                if (steps.Current is AsyncOperationHandle<ComputeShader> handle)
                    handle.WaitForCompletion();
            }
        }

        private bool TryBootPqs()
        {
            // Clear stale overrides from any previous run that crashed before End.
            RevertBootHarnessOverrides(Pqs);
            _hasSnapshot = true;
            // Revert any leaked body rotation override BEFORE snapshotting so a previous crashed
            // session doesn't bake a framing-induced rotation in as the new "initial". The sun's
            // baseline lives in SunCoupling itself (captured when Preview Controls registers the
            // Light), so the session just calls ResetToBaseline on End.
            RevertBodyRotationOverride(Body);
            _initialBodyRotation = Body != null ? Body.transform.rotation : Quaternion.identity;

            if (Pqs.settings == null)
                Pqs.settings = EditorPqsBootstrap.PQSGlobalSettings;
            // Setting the body can clone the data for height scaling. The renderer can then
            // clone it again for the preview shader. Neither copy owns the authoring sidecar.
            _authoredData = Pqs.UnscaledData;
            _authoredMaterial = _authoredData.materialSettings?.surfaceMaterial;
            bool booted = false;
            try
            {
                Pqs.SetCoreCelestialBodyData(Body);
                PrepareRendererForBoot(Pqs);
                BindInitialSceneView();
                Tools.DecalControllerHelper.Resolve(Pqs);
                booted = Pqs.BootForEditor();
                if (booted)
                {
                    _authoredDirtyCount = AuthoredDirtyCount();
                }
                return booted;
            }
            finally
            {
                _previewData = Pqs.data;
                _previewMaterial = _previewData != null ? _previewData.materialSettings?.surfaceMaterial : null;
                if (!booted)
                {
                    CameraDriver?.Unbind();
                    ShutdownPreview();
                    RevertBootHarnessOverrides(Pqs);
                }
            }
        }

        // Rises on every write to the authored PQSData or its surface material, including writes that bypass Undo.
        private int AuthoredDirtyCount()
        {
            if (_authoredData == null)
                return 0;

            Material material = _authoredData.materialSettings?.surfaceMaterial;
            return EditorUtility.GetDirtyCount(_authoredData) + (material != null ? EditorUtility.GetDirtyCount(material) : 0);
        }

        private void ShutdownPreview()
        {
            try
            {
                if (Pqs != null && Pqs.PQSRenderer != null)
                {
                    Pqs.PQSRenderer.ShutdownForEditor();
                }
            }
            finally
            {
                RestoreAuthoredData(Pqs, _authoredData, _previewData,
                    _previewMaterial != _authoredMaterial ? _previewMaterial : null);
                _authoredData = null;
                _previewData = null;
                _authoredMaterial = null;
                _previewMaterial = null;
            }
        }

        internal static void RestoreAuthoredData(PQS pqs, PQSData authored, PQSData preview, Material ownedMaterial)
        {
            if (pqs != null)
            {
                pqs.ReleasePreviewBuffers();
                pqs.ReleaseHeightSamplerCache();
                if (pqs.data == preview)
                {
                    pqs.data = authored;
                }
                pqs.ReleaseHeightScaledData();
            }
            if (ownedMaterial != null && !EditorUtility.IsPersistent(ownedMaterial))
            {
                UnityEngine.Object.DestroyImmediate(ownedMaterial);
            }
            if (preview != null && preview != authored && !EditorUtility.IsPersistent(preview))
            {
                UnityEngine.Object.DestroyImmediate(preview);
            }
        }

        private static void PrepareRendererForBoot(PQS pqs)
        {
            if (pqs.PQSRenderer == null)
                return;

            if (pqs.PQSRenderer.Pqs == null)
                pqs.PQSRenderer.Pqs = pqs;

            pqs.PQSRenderer.BootForEditor();

            if (pqs.PQSRenderer.PqsDecalController == null)
                pqs.PQSRenderer.PqsDecalController = pqs.PQSRenderer.GetComponent<PQSDecalController>();

            // GraphicsManager fires this from a cameraPQSChanged message at runtime, no GraphicsManager
            // in edit mode. Boot's UpdateQuadsInit reads the NativeLists CreateComputeBuffers allocates.
            pqs.PQSRenderer.InitResources();
        }

        private void BindInitialSceneView()
        {
            // Bind a camera target before BootForEditor so the initial UpdateQuads runs with
            // HasPrimaryTarget true and its TempJob allocations dispose normally.
            var sv = SceneView.lastActiveSceneView;
            if (sv != null)
            {
                CameraDriver?.Bind(sv);
            }
        }

        private static void ShowReadinessFailure(CoreCelestialBodyData body, ReadinessReport report)
        {
            var messages = string.Join("\n- ", report.Errors.Select(e => e.Message));
            EditorUtility.DisplayDialog(
                "Cannot start planet preview",
                $"Preview is unavailable for '{body.name}':\n\n- " + messages,
                "OK"
            );
        }

        private static void ShowBootFailure(CoreCelestialBodyData body)
        {
            EditorUtility.DisplayDialog(
                "Cannot start planet preview",
                $"PQS failed to initialize on '{body.name}'. Check the console for details.",
                "OK"
            );
        }

        /// <summary>
        /// Stops the session.
        /// </summary>
        /// <remarks>
        /// Tears down render hooks, releases the SceneView binding, deactivates the PQS, and reverts boot-harness prefab-instance overrides so the scene/prefab stays clean.
        /// </remarks>
        public void End()
        {
            if (!IsAlive)
                return;

            Unsubscribe();
            CameraDriver?.Unbind();
            // Drivers come down, in reverse, before anything touches the PQS. Scatter's compute buffers
            // are built from the terrain bridge, whose own resources are derived from a live sphere,
            // so tearing the sphere down first would dispose what the scatter side is still holding.
            for (int i = _drivers.Count - 1; i >= 0; i--)
            {
                _drivers[i].Detach();
            }
            // Force-complete the in-flight PQS subdivision job before any path that disables the
            // decal controller. PQSDecalController.OnDisable disposes its native arrays, and the
            // subdivision job is still reading them otherwise.
            if (Pqs != null)
            {
                DecalBaker.CancelQueuedRebuild(DecalControllerHelper.Resolve(Pqs, false));
                DecalBaker.CompletePendingSurfaceJob(Pqs);
            }
            if (Pqs != null && Pqs.isActive)
                Pqs.DeactivateSphere();
            // Reset _computeInitDone so the next preview boot re-runs PQSRenderer.CreateShaders.
            // Without this, GlobalMapScale and per-layer scales stay pinned to first-boot values
            // and PQSData edits never reach the GPU until Unity restarts.
            ShutdownPreview();
            if (Pqs != null && _hasSnapshot)
            {
                RevertBootHarnessOverrides(Pqs);
                Pqs.isActive = true;
                _hasSnapshot = false;
            }
            // Revert body rotation. If the body is a prefab instance, the rotation may have been
            // written as a prefab override during framing. RevertPropertyOverride clears that so the
            // prefab stays clean. Otherwise just write the snapshot back.
            if (Body != null)
            {
                if (PrefabUtility.IsPartOfPrefabInstance(Body.transform))
                {
                    var so = new SerializedObject(Body.transform);
                    var prop = so.FindProperty("m_LocalRotation");
                    if (prop != null)
                    {
                        PrefabUtility.RevertPropertyOverride(prop, InteractionMode.AutomatedAction);
                    }
                }
                else
                {
                    Body.transform.rotation = _initialBodyRotation;
                }
            }
            // Sun baseline is owned by SunCoupling (captured when the Light was registered) so the
            // restore is a single call.
            SunCoupling.ResetToBaseline();
            PreviewState?.Clear();
            ScatterState?.Clear();
            IsAlive = false;
            if (Active == this)
                Active = null;
            // Active just flipped to null, fire so subscribers can clear their UI markers.
            PlanetPreviewState.RaiseActiveChanged();
        }

        private void Subscribe()
        {
            EditorApplication.update += Tick;
            EditorApplication.quitting += End;
            EditorSceneManager.sceneClosing += OnSceneClosing;
            AssemblyReloadEvents.beforeAssemblyReload += OnBeforeAssemblyReload;
            EditorApplication.playModeStateChanged += OnPlayModeStateChanged;
            // OnRenderObject does not fire for the PQS in the editor scene context. Drive DrawPlanet
            // from the camera's begin event, which URP raises before it culls. Anything later is too late.
            CameraRenderEvents.OnBeginCamera += OnCameraPreCull;
        }

        private void Unsubscribe()
        {
            EditorApplication.update -= Tick;
            EditorApplication.quitting -= End;
            EditorSceneManager.sceneClosing -= OnSceneClosing;
            AssemblyReloadEvents.beforeAssemblyReload -= OnBeforeAssemblyReload;
            EditorApplication.playModeStateChanged -= OnPlayModeStateChanged;
            CameraRenderEvents.OnBeginCamera -= OnCameraPreCull;
        }

        private void OnCameraPreCull(Camera cam)
        {
            if (!IsAlive || !HasPreviewData || Pqs.PQSRenderer == null)
                return;
            if (CameraDriver == null || CameraDriver.BoundCamera == null || cam != CameraDriver.BoundCamera)
                return;
            if (!Pqs.isAlive || !Pqs.isActive || !Pqs.HasPrimaryTargetForRendering)
                return;
            // Drive the per-frame pipeline from the camera callback so _drawPlanetQueued is set and
            // consumed in the same frame. A separate tick at a different rate causes flicker.
            Pqs.UpdateSurfaceMaterial();
            Pqs.UpdateSphere();
            Pqs.PQSRenderer.LateUpdateForEditor();
            Pqs.PQSRenderer.DrawPlanet();
            // Drivers are pumped from here rather than from Tick for the same reason the PQS is.
            // Graphics draws only take effect inside the render loop, so a submission made from an
            // editor tick lands where nothing consumes it. They run after the terrain draw, on the
            // same camera, so culling and drawing agree on the view.
            foreach (IPreviewDriver driver in _drivers)
            {
                driver.Pump(cam);
            }
        }

        private void Tick()
        {
            if (!IsAlive)
                return;

            if (Body == null || (Class == BodyClass.SolidSurface && !HasPreviewData))
            {
                Debug.LogWarning("[PlanetAuthoringSession] Body or terrain binding changed. Restart the preview to use the new assets.");
                End();
                return;
            }

            double now = EditorApplication.timeSinceStartup;
            if (now - _lastTickTime < TICK_INTERVAL_SECONDS)
                return;
            _lastTickTime = now;

            int dirtyCount = AuthoredDirtyCount();
            if (dirtyCount != _authoredDirtyCount)
            {
                _authoredDirtyCount = dirtyCount;
                PqsLiveEditWatcher.QueueRefresh();
            }

            var sv = SceneView.lastActiveSceneView;
            if (sv == null)
                return;

            if (CameraDriver != null)
            {
                if (CameraDriver.BoundSceneView != sv)
                    CameraDriver.Bind(sv);
                else
                    CameraDriver.Sync();

                // PQS pipeline runs from OnCameraPreCull. Tick only handles bind and repaint requests.
                if (CameraDriver.CameraMoved)
                {
                    // Clip planes follow the camera rather than the last framing call. Dynamic
                    // clipping is off, so without this a descent from orbit to the surface keeps an
                    // orbital near plane and hides everything the author flew down to look at.
                    SceneViewFraming.RefreshClipPlanesForCamera(Pqs);
                    sv.Repaint();
                }
            }

            bool previewChanged = PreviewState != null && PreviewState.Update(sv.camera);
            bool scatterChanged = ScatterState != null && ScatterState.Update();
            if (previewChanged || scatterChanged)
                PlanetPreviewState.RaiseActiveChanged();
        }

        private void OnSceneClosing(Scene scene, bool removingScene)
        {
            // Release the native buffers while both prefab instances are still valid.
            if ((Body != null && Body.gameObject.scene == scene) || (Pqs != null && Pqs.gameObject.scene == scene))
            {
                End();
            }
        }

        private void OnBeforeAssemblyReload()
        {
            // Release native resources before domain reload drops static fields.
            End();
        }

        private void OnPlayModeStateChanged(PlayModeStateChange change)
        {
            // Catches the no-domain-reload case. Default play-mode entry already tears the session down.
            if (change == PlayModeStateChange.ExitingEditMode || change == PlayModeStateChange.EnteredPlayMode)
                End();
        }

        private static BodyClass ClassifyBody(CoreCelestialBodyData body)
        {
            var data = body.Core?.data;
            return data switch
            {
                null => BodyClass.Unknown,
                { isStar: true } => BodyClass.Star,
                { hasSolidSurface: false } => BodyClass.GasGiant,
                _ => BodyClass.SolidSurface,
            };
        }
    }
}
