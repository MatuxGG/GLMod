using System.Collections.Generic;
using Xunit;

namespace GLMod.Tests
{
    public class RpcSenderTests
    {
        [Fact]
        public void GameIdRpc_FromNonHost_IsRejected()
        {
            // Bughunt k0061: any player could send RPC 1 and set a forged game id on the non-hosts.
            Assert.False(GLRPCProcedure.IsTrustedSender(1, new List<string> { "999999" }, senderIsHost: false, senderName: "Bob"));
        }

        [Fact]
        public void GameIdRpc_FromHost_IsAccepted()
        {
            Assert.True(GLRPCProcedure.IsTrustedSender(1, new List<string> { "42" }, senderIsHost: true, senderName: "Host"));
        }

        [Theory]
        [InlineData(InnerNetClientPatch.DISCONNECT_INTERNAL_RPC_ID)]
        [InlineData(InnerNetClientPatch.HANDLE_DISCONNECT_RPC_ID)]
        [InlineData(InnerNetClientPatch.ON_DISCONNECT_RPC_ID)]
        public void DisconnectRpc_ForAnotherPlayer_IsRejected(int rpcId)
        {
            // Bughunt k0061: any player could record a disconnect for another player's name.
            Assert.False(GLRPCProcedure.IsTrustedSender(rpcId, new List<string> { "x", "Alice" }, senderIsHost: true, senderName: "Bob"));
        }

        [Theory]
        [InlineData(InnerNetClientPatch.DISCONNECT_INTERNAL_RPC_ID)]
        [InlineData(InnerNetClientPatch.HANDLE_DISCONNECT_RPC_ID)]
        [InlineData(InnerNetClientPatch.ON_DISCONNECT_RPC_ID)]
        public void DisconnectRpc_ForSender_IsAccepted(int rpcId)
        {
            Assert.True(GLRPCProcedure.IsTrustedSender(rpcId, new List<string> { "ExitGame", "Bob" }, senderIsHost: false, senderName: "Bob"));
        }

        [Fact]
        public void DisconnectRpc_OnDisconnectPayload_IsAccepted()
        {
            var values = InnerNetClientPatch.BuildOnDisconnectRpcValues("Bob");

            Assert.True(GLRPCProcedure.IsTrustedSender(InnerNetClientPatch.ON_DISCONNECT_RPC_ID, values, senderIsHost: false, senderName: "Bob"));
        }

        [Fact]
        public void DisconnectRpc_UnknownSenderOrShortPayload_IsRejected()
        {
            Assert.False(GLRPCProcedure.IsTrustedSender(InnerNetClientPatch.DISCONNECT_INTERNAL_RPC_ID, new List<string> { "", "" }, senderIsHost: false, senderName: null));
            Assert.False(GLRPCProcedure.IsTrustedSender(InnerNetClientPatch.DISCONNECT_INTERNAL_RPC_ID, new List<string> { "x" }, senderIsHost: false, senderName: "Bob"));
        }
    }
}
