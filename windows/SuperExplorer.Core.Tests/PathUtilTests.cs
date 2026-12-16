namespace SuperExplorer.Core.Tests;

public class PathUtilTests
{
    [Theory]
    [InlineData(@"C:\Users\me", @"C:\Users\me")]
    [InlineData(@"c:\users\me\", @"C:\users\me")]       // the drive letter in capitals, no trailing backslash, the case kept
    [InlineData(@"C:/Users/me", @"C:\Users\me")]         // forward slashes are separators too
    [InlineData(@"C:\a\.\b\..\c", @"C:\a\c")]
    [InlineData(@"C:\a\\b", @"C:\a\b")]
    [InlineData(@"C:\..\..", @"C:\")]                    // nothing above a root
    [InlineData(@"C:", @"C:\")]
    [InlineData(@"C:\", @"C:\")]
    [InlineData(@"\\server\share\folder\", @"\\server\share\folder")]
    [InlineData(@"\\server\share\", @"\\server\share")]
    [InlineData(@"\\server\share\a\..\..", @"\\server\share")]
    [InlineData(@"\\?\C:\long\path", @"C:\long\path")]
    [InlineData(@"\\?\UNC\server\share\x", @"\\server\share\x")]
    [InlineData("", "")]
    public void Normalize(string input, string expected) => Assert.Equal(expected, PathUtil.Normalize(input));

    [Fact]
    public void RootsHaveNothingAboveThem()
    {
        Assert.True(PathUtil.IsRoot(@"C:\"));
        Assert.True(PathUtil.IsRoot(@"c:"));
        Assert.True(PathUtil.IsRoot(@"\\server\share"));
        Assert.False(PathUtil.IsRoot(@"C:\Users"));
        Assert.False(PathUtil.IsRoot(@"\\server\share\x"));
        Assert.Equal(@"C:\", PathUtil.Parent(@"C:\"));
        Assert.Equal(@"\\server\share", PathUtil.Parent(@"\\server\share"));
    }

    [Fact]
    public void ParentAndName()
    {
        Assert.Equal(@"C:\Users", PathUtil.Parent(@"C:\Users\me"));
        Assert.Equal(@"C:\", PathUtil.Parent(@"C:\Users"));
        Assert.Equal(@"\\server\share", PathUtil.Parent(@"\\server\share\x"));
        Assert.Equal("me", PathUtil.Name(@"C:\Users\me\"));
        Assert.Equal(@"C:\", PathUtil.Name(@"C:\"));
        Assert.Equal(@"C:\Users\me", PathUtil.Combine(@"C:\Users", "me"));
        Assert.Equal(@"C:\Users", PathUtil.Combine(@"C:\", "Users"));
    }

    [Fact]
    public void CaseDoesNotMakeAnotherFolder()
    {
        Assert.True(PathUtil.Same(@"C:\Users\Me", @"c:\users\me\"));
        Assert.False(PathUtil.Same(@"C:\Users\Me", @"C:\Users\Me2"));
        Assert.False(PathUtil.Same(null, @"C:\"));
    }

    [Fact]
    public void InsideGoesByWholeComponentsNeverByTheStartOfAName()
    {
        Assert.True(PathUtil.IsInside(@"C:\a\b\c", @"C:\a\b"));
        Assert.True(PathUtil.IsInside(@"c:\A\B\c", @"C:\a\b"));
        Assert.True(PathUtil.IsInside(@"C:\a", @"C:\"));
        Assert.False(PathUtil.IsInside(@"C:\a\bc", @"C:\a\b"));
        Assert.False(PathUtil.IsInside(@"C:\a\b", @"C:\a\b"));     // a folder is not inside itself
        Assert.False(PathUtil.IsInside(@"D:\a\b\c", @"C:\a\b"));
    }
}
