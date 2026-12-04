using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using AmongUs.GameOptions;
using GLMod.Class;
using GLMod.Constants;
using HarmonyLib;
using Xunit;

namespace GLMod.Tests
{
    /// <summary>
    /// What a new Among Us version can break without breaking the build: Harmony resolves its patch
    /// targets and injects the parameters of the patch methods by name at runtime, and the menu
    /// translates vanilla role names through role.&lt;Name&gt; keys. Run against the game libraries of
    /// GameVersion (Directory.Build.props), so a game update shows these failures in CI.
    /// </summary>
    public class GameCompatibilityTests
    {
        private static readonly string[] PatchMethodNames = { "Prefix", "Postfix", "Finalizer", "Transpiler" };

        // Injected by Harmony whatever the original method (https://harmony.pardeike.net/articles/patching-injections.html)
        private static readonly HashSet<string> SpecialParameters = new HashSet<string>
        {
            "__instance", "__result", "__resultRef", "__state", "__args", "__originalMethod",
            "__runOriginal", "__exception", "instructions", "generator", "original",
        };

        public static IEnumerable<object[]> PatchClasses()
        {
            var assemblies = new[] { typeof(global::GLMod.GLMod).Assembly, typeof(global::GLMod.TestHarness.TestHarnessPlugin).Assembly };
            return assemblies
                .SelectMany(assembly => assembly.GetTypes())
                .Where(type => type.GetCustomAttributes<HarmonyPatch>(false).Any())
                .OrderBy(type => type.FullName)
                .Select(type => new object[] { type.FullName });
        }

        private static Type FindType(string fullName)
        {
            return new[] { typeof(global::GLMod.GLMod).Assembly, typeof(global::GLMod.TestHarness.TestHarnessPlugin).Assembly }
                .Select(assembly => assembly.GetType(fullName))
                .First(type => type != null);
        }

        [Fact]
        public void PatchClassesAreFound()
        {
            Assert.True(PatchClasses().Count() >= 20, "Harmony patch classes of GLMod and the harness not found");
        }

        [Theory]
        [MemberData(nameof(PatchClasses))]
        public void PatchTargetExistsAndPatchParametersMatch(string patchClassName)
        {
            Type patchClass = FindType(patchClassName);
            HarmonyMethod classInfo = HarmonyMethod.Merge(HarmonyMethodExtensions.GetFromType(patchClass));

            MethodInfo[] patchMethods = patchClass
                .GetMethods(BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly)
                .Where(IsPatchMethod)
                .ToArray();
            Assert.NotEmpty(patchMethods);

            foreach (MethodInfo patchMethod in patchMethods)
            {
                var info = HarmonyMethod.Merge(new List<HarmonyMethod> { classInfo, HarmonyMethod.Merge(HarmonyMethodExtensions.GetFromMethod(patchMethod)) });
                MethodBase original = ResolveOriginal(info, patchClassName);
                CheckParameters(patchMethod, original, info.declaringType);
            }
        }

        private static bool IsPatchMethod(MethodInfo method)
        {
            return PatchMethodNames.Contains(method.Name)
                || method.IsDefined(typeof(HarmonyPrefix))
                || method.IsDefined(typeof(HarmonyPostfix))
                || method.IsDefined(typeof(HarmonyFinalizer))
                || method.IsDefined(typeof(HarmonyTranspiler));
        }

        /// <summary>Same lookup as Harmony, which throws on an ambiguous or missing target at runtime.</summary>
        private static MethodBase ResolveOriginal(HarmonyMethod info, string patchClassName)
        {
            string target = $"{info.declaringType?.FullName}.{info.methodName} ({info.methodType ?? MethodType.Normal}) patched by {patchClassName}";
            Assert.True(info.declaringType != null, $"No target type: {target}");

            MethodBase original;
            try
            {
                switch (info.methodType ?? MethodType.Normal)
                {
                    case MethodType.Getter:
                        original = AccessTools.PropertyGetter(info.declaringType, info.methodName);
                        break;
                    case MethodType.Setter:
                        original = AccessTools.PropertySetter(info.declaringType, info.methodName);
                        break;
                    case MethodType.Constructor:
                        original = AccessTools.Constructor(info.declaringType, info.argumentTypes);
                        break;
                    case MethodType.StaticConstructor:
                        original = info.declaringType.TypeInitializer;
                        break;
                    default:
                        if (info.argumentTypes == null)
                        {
                            // Harmony takes the parameterless overload when the name alone is ambiguous
                            var overloads = AccessTools.GetDeclaredMethods(info.declaringType).Where(m => m.Name == info.methodName).ToList();
                            Assert.True(overloads.Count <= 1 || overloads.Any(m => m.GetParameters().Length == 0),
                                $"Ambiguous target, the game now has {overloads.Count} overloads (add the argument types to [HarmonyPatch]): {target}");
                        }
                        original = AccessTools.Method(info.declaringType, info.methodName, info.argumentTypes);
                        break;
                }
            }
            catch (Exception e) when (!(e is Xunit.Sdk.XunitException))
            {
                throw new Xunit.Sdk.XunitException($"Target cannot be resolved ({e.GetType().Name}: {e.Message}): {target}");
            }

            Assert.True(original != null, $"Target not found in the game: {target}");
            return original;
        }

        private static void CheckParameters(MethodInfo patchMethod, MethodBase original, Type declaringType)
        {
            string[] originalNames = original.GetParameters().Select(p => p.Name).ToArray();
            foreach (ParameterInfo parameter in patchMethod.GetParameters())
            {
                string where = $"parameter '{parameter.Name}' of {patchMethod.DeclaringType.FullName}.{patchMethod.Name}, original {original.DeclaringType.FullName}.{original.Name}({string.Join(", ", originalNames)})";

                var argument = parameter.GetCustomAttribute<HarmonyArgument>();
                if (argument != null)
                {
                    if (argument.OriginalName != null)
                    {
                        Assert.True(originalNames.Contains(argument.OriginalName), $"[HarmonyArgument(\"{argument.OriginalName}\")] not a parameter of the original: {where}");
                    }
                    else
                    {
                        Assert.True(argument.Index >= 0 && argument.Index < originalNames.Length, $"[HarmonyArgument({argument.Index})] out of range: {where}");
                    }
                    continue;
                }

                string name = parameter.Name;
                if (SpecialParameters.Contains(name) || (name.StartsWith("__") && !name.StartsWith("___") && int.TryParse(name.Substring(2), out _)))
                {
                    continue;
                }
                if (name.StartsWith("___"))
                {
                    Assert.True(AccessTools.Field(declaringType, name.Substring(3)) != null || AccessTools.Property(declaringType, name.Substring(3)) != null,
                        $"Injected field not found in the game: {where}");
                    continue;
                }
                Assert.True(originalNames.Contains(name), $"Not a parameter of the original (renamed by the game?): {where}");
            }
        }

        /// <summary>
        /// The Last game tab shows vanilla roles through role.&lt;Name&gt; (§3.12): a role added by a game
        /// update needs its key in en.json (and fr.json when its official French name is known).
        /// CrewmateGhost / ImpostorGhost are the plain ghosts of crewmates and impostors, not roles.
        /// </summary>
        [Fact]
        public void EveryVanillaRoleHasAnEnglishName()
        {
            var assembly = typeof(TranslationTable).Assembly;
            using Stream stream = assembly.GetManifestResourceStream(GameConstants.TRANSLATION_RESOURCE_PREFIX + "en.json");
            using var reader = new StreamReader(stream);
            var english = JsonSerializer.Deserialize<Dictionary<string, string>>(reader.ReadToEnd());

            var missing = Enum.GetNames(typeof(RoleTypes))
                .Where(role => role != nameof(RoleTypes.CrewmateGhost) && role != nameof(RoleTypes.ImpostorGhost))
                .Where(role => !english.ContainsKey("role." + role))
                .ToList();

            Assert.True(missing.Count == 0, "Vanilla roles without role.<Name> in en.json: " + string.Join(", ", missing));
        }
    }
}
