using GLMod.Enums;
using GLMod.GLEntities;
using GLMod.Services.Implementations;
using Xunit;

namespace GLMod.Tests
{
    /// <summary>
    /// k0062: a host leaving while /game/start was pending had Step reset to Initial, then the late
    /// response set it back to GameIdSynced (then PlayersRecorded), so the next game was never started
    /// and its winners were written into the old game.
    /// </summary>
    public class SendGameResultTests
    {
        private static GLGame Game()
            => new GLGame("******", "TheSkeld", false, "Vanilla");

        [Fact]
        public void K0062_DisconnectDuringRequest_ResultIgnored()
        {
            GLGame game = Game();

            // InnerNetClientPatch resets Step to Initial without touching CurrentGame
            Assert.False(GameStateManager.IsSendGameResultCurrent(game, game, GameStep.Initial));
        }

        [Fact]
        public void K0062_GameReplacedOrResetDuringRequest_ResultIgnored()
        {
            GLGame game = Game();

            Assert.False(GameStateManager.IsSendGameResultCurrent(game, Game(), GameStep.GameSent));
            Assert.False(GameStateManager.IsSendGameResultCurrent(game, null, GameStep.GameSent));
            Assert.False(GameStateManager.IsSendGameResultCurrent(null, null, GameStep.GameSent));
        }

        [Fact]
        public void K0062_NothingChanged_ResultApplied()
        {
            GLGame game = Game();

            Assert.True(GameStateManager.IsSendGameResultCurrent(game, game, GameStep.GameSent));
        }
    }
}
