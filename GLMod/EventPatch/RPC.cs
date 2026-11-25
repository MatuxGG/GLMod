using Epic.OnlineServices.Logging;
using HarmonyLib;
using Hazel;
using Iced.Intel;
using Steamworks;
using System;
using System.Collections.Generic;
using System.Collections;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using UnityEngine;
using GLMod.Enums;
using GLMod.Constants;
using static Il2CppSystem.Linq.Expressions.Interpreter.CastInstruction.CastInstructionNoT;
using GLMod.Class;

namespace GLMod
{

    enum CustomRPC
    {
        HandleRpc = 240
    }
    public static class GLRPCProcedure
    {
        public static void makeRpcCall(int id, List<string> values)
        {
            try
            {
                string logMessage = $"[makeRPC] {id.ToString()}: ";
                logMessage += string.Join(',', values);
                GLMod.log(logMessage);
                MessageWriter writer = AmongUsClient.Instance.StartRpcImmediately(PlayerControl.LocalPlayer.NetId,
                                (byte)CustomRPC.HandleRpc, Hazel.SendOption.Reliable, -1);
                writer.Write(id);
                writer.Write(values.Count);
                foreach (string value in values)
                {
                    writer.Write(value);
                }
                AmongUsClient.Instance.FinishRpcImmediately(writer);
            }
            catch (Exception e)
            {
                GLMod.log("Error in RPC Call: " + e.Message);
            }
        }

        /// <summary>
        /// RPC 1 (game id) is only accepted from the host; RPCs 2-4 (disconnects) only when the
        /// declared name is the sender's own, as the InnerNetClientPatch senders always do.
        /// </summary>
        public static bool IsTrustedSender(int id, List<string> values, bool senderIsHost, string senderName)
        {
            switch (id)
            {
                case 1:
                    return senderIsHost;
                case InnerNetClientPatch.DISCONNECT_INTERNAL_RPC_ID:
                case InnerNetClientPatch.HANDLE_DISCONNECT_RPC_ID:
                case InnerNetClientPatch.ON_DISCONNECT_RPC_ID:
                    return values != null && values.Count >= 2
                        && !string.IsNullOrEmpty(senderName) && values[1] == senderName;
                default:
                    return true;
            }
        }

        public static IEnumerator handleRpc(int id, List<string> values)
        {
            string logMessage = $"[HandleRPC] {id.ToString()}: ";
            logMessage += string.Join(',', values);
            GLMod.log(logMessage);

            switch (id)
            {
                case 1: // Step 4: Receive Game Id for non host
                        // Wait until the game is on the right step and currentGame exists
                    while (GLMod.GameStateManager.Step != GameStep.GameIdSynced || GLMod.GameStateManager.CurrentGame == null)
                    {
                        yield return new WaitForSeconds(GameConstants.RPC_POLLING_INTERVAL);
                    }

                    try
                    {
                        GLMod.GameStateManager.CurrentGame.SetId(int.Parse(values[0]));
                        GLMod.GameStateManager.Step = GameStep.PlayersRecorded;
                    }
                    catch (Exception ex)
                    {
                        GLMod.log("[HandleRpc Case 1] Catch exception " + ex.Message);
                    }

                    GLMod.UpdateRpcStep();
                    break;

                case 2: // DisconnectInternal
                    string reason = InnerNetClientPatch.BuildDisconnectAction(id, values[0]);
                    string playerName = values[1] ?? "";
                    BackgroundEvents.handleDc(reason, playerName);
                    break;

                case 3: // HandleDisconnect
                    string reason2 = InnerNetClientPatch.BuildDisconnectAction(id, values[0]);
                    string playerName2 = values[1] ?? "";
                    BackgroundEvents.handleDc(reason2, playerName2);
                    break;

                case 4: // OnDisconnect
                    string reason3 = InnerNetClientPatch.BuildDisconnectAction(id, values[0]);
                    string playerName3 = values[1] ?? "";
                    BackgroundEvents.handleDc(reason3, playerName3);
                    break;

                // Add other cases here...

                default:
                    GLMod.log("Unhandled prefix: " + id);
                    break;
            }
        }

        [HarmonyPatch(typeof(PlayerControl), nameof(PlayerControl.HandleRpc))]
        class HandleRpcPatch
        {
            static void Postfix(PlayerControl __instance, [HarmonyArgument(0)] byte callId, [HarmonyArgument(1)] MessageReader reader)
            {
                byte packetId = callId;
                switch (packetId)
                {
                    case (byte)CustomRPC.HandleRpc:
                        int id = reader.ReadInt32();
                        int valuesLength = reader.ReadInt32();
                        List<string> values = new List<string>() { };

                        for (int i = 0; i < valuesLength; i++)
                        {
                            values.Add(reader.ReadString() ?? "");
                        }

                        // makeRpcCall sends on the sender's own PlayerControl: __instance is the sender
                        bool senderIsHost = __instance != null && AmongUsClient.Instance != null
                            && __instance.OwnerId == AmongUsClient.Instance.HostId;
                        string senderName = __instance?.Data?.PlayerName;
                        if (!GLRPCProcedure.IsTrustedSender(id, values, senderIsHost, senderName))
                        {
                            GLMod.log("[HandleRPC] Ignored RPC " + id + " from untrusted sender");
                            break;
                        }

                        CoroutineRunner.Run(GLRPCProcedure.handleRpc(id, values));
                        break;
                }
            }
        }
    }
}