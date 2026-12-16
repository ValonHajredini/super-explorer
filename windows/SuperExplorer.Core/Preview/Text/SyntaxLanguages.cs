namespace SuperExplorer.Core;

// The words of each language the generic scanner colours. Not a grammar: keywords, builtin types, literals, comments, strings,
// numbers, `@attributes`, `$variables`, `#directives`, names that are called or declared, and capitalised type names.


internal static class SpecTable
{
    internal static HashSet<string> Words(string text) =>
        new(text.Split([' ', '\n', '\r'], StringSplitOptions.RemoveEmptyEntries));

    private static readonly StringRule DoubleQuote = new("\"");
    private static readonly StringRule SingleQuote = new("'");
    private static StringRule Backtick => new("`", multiline: true);
    private static StringRule TripleDouble => new("\"\"\"", multiline: true);
    private static StringRule TripleSingle => new("'''", multiline: true);
    private static List<string> CLine => ["//"];
    private static List<BlockComment> CBlock => [new BlockComment("/*", "*/")];

    private const string CFamilyKeywords =
        "if else for while do switch case default break continue return goto sizeof typedef struct union enum static extern const volatile "
        + "register inline auto signed unsigned void";

    internal static readonly Dictionary<SyntaxLanguage, LanguageSpec> Table = Build();

    private static Dictionary<SyntaxLanguage, LanguageSpec> Build()
    {
        var t = new Dictionary<SyntaxLanguage, LanguageSpec>();

        // Swift
        var swift = new LanguageSpec
        {
            LineComments = CLine, BlockComments = [new BlockComment("/*", "*/", nests: true)],
            Strings = [TripleDouble, DoubleQuote],
            Keywords = Words("""
                associatedtype class deinit enum extension fileprivate func import init inout internal let open operator private precedencegroup
                protocol public rethrows static struct subscript typealias var break case catch continue default defer do else fallthrough for guard
                if in repeat return throw switch where while as await async is throws try actor any some each consume copy borrowing consuming
                nonisolated isolated mutating nonmutating override final lazy weak unowned indirect convenience required optional dynamic get set
                willSet didSet macro package sending
                """),
            Literals = Words("true false nil self Self super"),
            Types = Words("Int Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 Float Double Bool String Character Substring Array Dictionary Set Optional Any AnyObject Void Never Result Data Date URL UUID"),
            DeclaresType = Words("class struct enum protocol extension actor typealias associatedtype"),
            DeclaresFunction = Words("func"),
            CapitalizedAreTypes = true,
            Prefixes = new() { ['@'] = SyntaxKind.Attribute },
            Directive = true, DirectiveAnywhere = true,
        };
        t[SyntaxLanguage.Swift] = swift;

        // JavaScript, TypeScript
        var js = new LanguageSpec
        {
            LineComments = CLine, BlockComments = CBlock, Strings = [DoubleQuote, SingleQuote, Backtick],
            Keywords = Words("""
                async await break case catch class const continue debugger default delete do else export extends finally for from function if import in
                instanceof let new of return static super switch this throw try typeof var void while with yield get set as
                """),
            Literals = Words("true false null undefined NaN Infinity"),
            Types = Words("Array Object String Number Boolean Map Set Promise Symbol Date RegExp Error JSON Math console window document"),
            DeclaresType = Words("class"), DeclaresFunction = Words("function"),
            CapitalizedAreTypes = true,
            IdentifiersMayStartWith = ['$'], IdentifierExtras = ['$'],
            Prefixes = new() { ['@'] = SyntaxKind.Attribute },
        };
        t[SyntaxLanguage.JavaScript] = js;

        var ts = js.Copy();
        ts.Keywords.UnionWith(Words("""
            abstract declare enum implements interface keyof namespace private protected public readonly type module infer is satisfies override
            unique asserts accessor
            """));
        ts.Types.UnionWith(Words("string number boolean any unknown never void object symbol bigint"));
        ts.DeclaresType.UnionWith(Words("interface enum type namespace"));
        t[SyntaxLanguage.TypeScript] = ts;

        // Python
        t[SyntaxLanguage.Python] = new LanguageSpec
        {
            LineComments = ["#"], Strings = [TripleDouble, TripleSingle, DoubleQuote, SingleQuote], StringPrefixes = true,
            Keywords = Words("""
                and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or
                pass raise return try while with yield match case
                """),
            Literals = Words("True False None self cls"),
            Types = Words("int float str bool list dict set tuple bytes bytearray object type complex frozenset range"),
            Functions = Words("print len open isinstance enumerate zip map filter sorted sum min max abs input super"),
            DeclaresType = Words("class"), DeclaresFunction = Words("def"),
            CapitalizedAreTypes = true,
            Prefixes = new() { ['@'] = SyntaxKind.Attribute },
        };

        // JSON
        t[SyntaxLanguage.Json] = new LanguageSpec
        {
            LineComments = CLine, BlockComments = CBlock, Strings = [DoubleQuote], StringKeys = true, // JSON with comments
            Literals = Words("true false null"),
        };

        // YAML
        t[SyntaxLanguage.Yaml] = new LanguageSpec
        {
            LineComments = ["#"], CommentNeedsBlankBefore = true,
            Strings = [DoubleQuote, new StringRule("'", escape: null)], StringKeys = true, KeyColon = true,
            Literals = Words("true false yes no on off null ~ True False Null"),
            IdentifierExtras = ['-', '.', '/'],
            Prefixes = new() { ['&'] = SyntaxKind.Variable, ['*'] = SyntaxKind.Variable, ['!'] = SyntaxKind.Meta },
        };

        // shell
        t[SyntaxLanguage.Shell] = new LanguageSpec
        {
            LineComments = ["#"], CommentNeedsBlankBefore = true,
            Strings = [DoubleQuote, new StringRule("'", escape: null), new StringRule("`")],
            Keywords = Words("""
                if then else elif fi for while until do done case esac in function select time coproc return break continue exit local export readonly
                declare typeset unset shift source alias set trap eval exec
                """),
            Functions = Words("""
                echo printf cd pwd ls cat grep sed awk find mkdir rm cp mv chmod chown touch tar curl wget git sudo test read kill wait jobs head tail
                sort uniq wc xargs ssh scp rsync make brew npm pnpm yarn pip python python3 node swift open which env true false
                """),
            DeclaresFunction = Words("function"),
            VariableBraces = true, IdentifierExtras = ['-'],
        };

        // C family
        var c = new LanguageSpec
        {
            LineComments = CLine, BlockComments = CBlock, Strings = [DoubleQuote, SingleQuote],
            Keywords = Words(CFamilyKeywords),
            Types = Words("int char short long float double bool size_t ssize_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t uintptr_t FILE"),
            Literals = Words("true false NULL nullptr"),
            DeclaresType = Words("struct union enum"),
            Directive = true, IncludeAngles = true,
        };
        t[SyntaxLanguage.C] = c;

        var cpp = c.Copy();
        cpp.Keywords.UnionWith(Words("""
            class namespace template typename using new delete try catch throw public private protected virtual override final constexpr noexcept
            explicit operator this friend mutable decltype static_cast dynamic_cast reinterpret_cast const_cast co_await co_return co_yield
            """));
        cpp.Types.UnionWith(Words("string vector map set unique_ptr shared_ptr optional"));
        cpp.DeclaresType.UnionWith(Words("class namespace"));
        cpp.CapitalizedAreTypes = true;
        t[SyntaxLanguage.Cpp] = cpp;

        var objc = cpp.Copy();
        objc.Keywords.UnionWith(Words("self super nil id SEL IMP BOOL YES NO @interface @implementation @end @property @protocol @selector"));
        objc.Literals.UnionWith(Words("nil YES NO"));
        objc.Prefixes = new() { ['@'] = SyntaxKind.Keyword };
        t[SyntaxLanguage.ObjC] = objc;

        var java = new LanguageSpec
        {
            LineComments = CLine, BlockComments = CBlock, Strings = [TripleDouble, DoubleQuote, SingleQuote],
            Keywords = Words("""
                abstract assert break case catch class const continue default do else enum extends final finally for goto if implements import
                instanceof interface native new package private protected public return static strictfp super switch synchronized this throw throws
                transient try volatile while var record sealed permits yield fun val object when is as in out override open data
                """),
            Types = Words("boolean byte char double float int long short void String Object Integer Long Double List Map Set"),
            Literals = Words("true false null"),
            DeclaresType = Words("class interface enum record object"),
            CapitalizedAreTypes = true,
            Prefixes = new() { ['@'] = SyntaxKind.Attribute },
        };
        t[SyntaxLanguage.Java] = java;

        var kotlin = java.Copy();
        kotlin.Keywords.UnionWith(Words("fun val var object companion init constructor suspend inline reified lateinit by typealias when"));
        kotlin.DeclaresFunction = Words("fun");
        kotlin.Types.UnionWith(Words("Int Long Double Float Boolean Unit Any Nothing Array"));
        t[SyntaxLanguage.Kotlin] = kotlin;

        var cs = java.Copy();
        cs.Keywords.UnionWith(Words("""
            namespace using internal readonly ref out params virtual override sealed partial async await delegate event get set value is as in
            foreach lock unsafe fixed checked unchecked operator implicit explicit
            """));
        cs.Types.UnionWith(Words("bool string object decimal var dynamic sbyte byte ushort uint ulong"));
        cs.DeclaresType.UnionWith(Words("namespace struct interface"));
        t[SyntaxLanguage.CSharp] = cs;

        // Go
        t[SyntaxLanguage.Go] = new LanguageSpec
        {
            LineComments = CLine, BlockComments = CBlock, Strings = [DoubleQuote, Backtick, SingleQuote],
            Keywords = Words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var"),
            Types = Words("int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr float32 float64 complex64 complex128 bool byte rune string error any"),
            Literals = Words("true false nil iota"),
            Functions = Words("make new len cap append copy delete close panic recover print println"),
            DeclaresFunction = Words("func"), DeclaresType = Words("type"),
            CapitalizedAreTypes = false,
        };

        // Rust
        t[SyntaxLanguage.Rust] = new LanguageSpec
        {
            LineComments = CLine, BlockComments = [new BlockComment("/*", "*/", nests: true)],
            Strings = [DoubleQuote, SingleQuote], RustChars = true,
            Keywords = Words("""
                as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static
                struct super trait type unsafe use where while union
                """),
            Types = Words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box Rc Arc Self"),
            Literals = Words("true false self None Some Ok Err"),
            DeclaresFunction = Words("fn"), DeclaresType = Words("struct enum trait type union mod"),
            CapitalizedAreTypes = true, Macros = true, Directive = true, AttributeBrackets = true,
        };

        // Ruby
        t[SyntaxLanguage.Ruby] = new LanguageSpec
        {
            LineComments = ["#"], CommentNeedsBlankBefore = true,
            Strings = [DoubleQuote, SingleQuote, new StringRule("`")],
            Keywords = Words("""
                alias and begin break case class def defined? do else elsif end ensure for if in module next not or redo rescue retry return self
                super then undef unless until when while yield require require_relative include extend attr_accessor attr_reader attr_writer
                private protected public raise lambda proc loop puts print
                """),
            Literals = Words("true false nil self"),
            DeclaresFunction = Words("def"), DeclaresType = Words("class module"),
            CapitalizedAreTypes = true,
            Prefixes = new() { ['@'] = SyntaxKind.Variable, ['$'] = SyntaxKind.Variable, [':'] = SyntaxKind.Literal },
        };

        // PHP, Lua, SQL
        t[SyntaxLanguage.Php] = new LanguageSpec
        {
            LineComments = ["//", "#"], BlockComments = CBlock, Strings = [DoubleQuote, SingleQuote],
            Keywords = Words("""
                abstract and as break case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach
                endif endswitch endwhile extends final finally fn for foreach function global if implements include include_once instanceof
                insteadof interface isset list match namespace new or print private protected public readonly require require_once return static
                switch throw trait try unset use var while xor yield
                """),
            Literals = Words("true false null TRUE FALSE NULL"),
            DeclaresFunction = Words("function"), DeclaresType = Words("class interface trait"),
            CapitalizedAreTypes = true,
            Prefixes = new() { ['$'] = SyntaxKind.Variable },
        };
        t[SyntaxLanguage.Lua] = new LanguageSpec
        {
            LineComments = ["--"], BlockComments = [new BlockComment("--[[", "]]")],
            Strings = [new StringRule("[[", close: "]]", escape: null, multiline: true), DoubleQuote, SingleQuote],
            Keywords = Words("and break do else elseif end for function goto if in local not or repeat return then until while"),
            Literals = Words("true false nil self"),
            DeclaresFunction = Words("function"),
        };
        t[SyntaxLanguage.Sql] = new LanguageSpec
        {
            LineComments = ["--"], BlockComments = CBlock,
            Strings = [new StringRule("'", escape: null, multiline: true), new StringRule("\"", escape: null)],
            CaseInsensitive = true,
            Keywords = Words("""
                select from where and or not in is null like between exists insert into values update set delete create alter drop table index view
                database schema join inner left right outer full cross on as group by order having limit offset union all distinct case when then
                else end primary key foreign references default constraint unique check with begin commit rollback transaction grant revoke
                asc desc using returning if replace trigger function procedure
                """),
            Types = Words("int integer bigint smallint tinyint serial varchar char text boolean bool date time timestamp datetime decimal numeric float double real blob json uuid"),
            Literals = Words("true false null"),
        };

        // config files, Dockerfile, Makefile
        t[SyntaxLanguage.Ini] = new LanguageSpec
        {
            LineComments = ["#", ";"], CommentOnlyAtLineStart = true,
            Strings = [DoubleQuote, new StringRule("'", escape: null)],
            KeyEquals = true, SectionHeaders = true,
            Literals = Words("true false yes no on off null"),
            IdentifierExtras = ['-', '.', '/'],
        };
        t[SyntaxLanguage.Dockerfile] = new LanguageSpec
        {
            LineComments = ["#"], Strings = [DoubleQuote, new StringRule("'", escape: null)],
            CaseInsensitive = true, KeywordsOnlyAtLineStart = true,
            Keywords = Words("from run cmd label maintainer expose env add copy entrypoint volume user workdir arg onbuild stopsignal healthcheck shell"),
            VariableBraces = true,
        };
        t[SyntaxLanguage.Makefile] = new LanguageSpec
        {
            LineComments = ["#"], Strings = [DoubleQuote, new StringRule("'", escape: null)],
            KeywordsOnlyAtLineStart = true,
            Keywords = Words("include sinclude -include ifeq ifneq ifdef ifndef else endif define endef export unexport override vpath"),
            TargetColon = true, VariableParens = true, VariableBraces = true,
            IdentifierExtras = ['-', '.', '/'],
            Prefixes = new() { ['.'] = SyntaxKind.Meta },
        };
        return t;
    }
}

internal sealed partial class LanguageSpec
{
    internal static LanguageSpec? For(SyntaxLanguage language) => SpecTable.Table.GetValueOrDefault(language);
}
