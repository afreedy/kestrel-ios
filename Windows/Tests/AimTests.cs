namespace Kestrel.Tests;

public class AimTests
{
    static readonly Spot At = new(0.5, 0.5);
    static readonly Box Here = new(0.4, 0.48, 0.2, 0.04), NextRow = new(0.4, 0.53, 0.2, 0.03), Far = new(0.4, 0.1, 0.2, 0.04);
    static bool Gone(Exception e) => e is TimeoutException;

    [Fact] public void AnErrorAfterPressingIsNeverPressedAgain()
    {
        int pressed = 0;
        Assert.Equal(Pressed.Maybe, Aiming.Press(() => () => { pressed++; throw new TimeoutException(); }, Gone)); Assert.Equal(1, pressed);
        Assert.Equal(Pressed.Yes, Aiming.Press(() => () => pressed++, Gone));
    }
    [Fact] public void OnlyWhatSentNothingIsLeftToTheMouse()
    {
        Assert.Equal(Pressed.No, Aiming.Press(() => null, Gone));
        Assert.Equal(Pressed.No, Aiming.Press(() => throw new TimeoutException(), Gone));
        Assert.Throws<ArgumentException>(() => Aiming.Press(() => () => throw new ArgumentException(), Gone));
    }
    [Fact] public void AFieldThatKeptTheKeysIsNotTheOneThatWasClicked()
    {
        foreach (var box in new[] { Far, NextRow }) { Assert.False(Aiming.Lands(new(true, box), At, true)); Assert.True(Aiming.Elsewhere(new(true, box), At, true)); }
    }
    [Fact] public void TheRightFieldIsRightAtOnce()
    {
        Assert.True(Aiming.Lands(new(true, Here), At, true)); Assert.True(Aiming.Lands(new(true, Far, Target: true), At, true));
        Assert.True(Aiming.Lands(new(true, Far, Moved: true), At, true)); Assert.True(Aiming.Lands(new(true, NextRow), At, false));
    }
    [Fact] public void WhatCannotBeToldNeverBlocksTyping()
    {
        Assert.True(Aiming.Lands(new(true, null), At, true)); Assert.True(Aiming.Lands(new(true, new(0, 0, 0.001, 0.001)), At, true));
        Assert.False(Aiming.Lands(new(false, new(0, 0, 1, 1)), At, true)); Assert.False(Aiming.Elsewhere(new(false, new(0, 0, 1, 1)), At, true));
    }
}
