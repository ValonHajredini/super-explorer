import Foundation

// The words of each language the generic scanner colours. Not a grammar: keywords, builtin types, literals, comments, strings,
// numbers, `@attributes`, `$variables`, `#directives`, names that are called or declared, and capitalised type names.

private func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)) }

extension LanguageSpec {
    static func spec(for language: SyntaxLanguage) -> LanguageSpec? { table[language] }

    private static let doubleQuote = StringRule("\"")
    private static let singleQuote = StringRule("'")
    private static let backtick = StringRule("`", multiline: true)
    private static let tripleDouble = StringRule("\"\"\"", multiline: true)
    private static let tripleSingle = StringRule("'''", multiline: true)
    private static let cLineAndBlock: (lines: [[UInt16]], blocks: [BlockComment]) = ([Tokenizer.ascii("//")], [BlockComment("/*", "*/")])

    private static let cFamilyKeywords = """
        if else for while do switch case default break continue return goto sizeof typedef struct union enum static extern const volatile \
        register inline auto signed unsigned void
        """

    private static let table: [SyntaxLanguage: LanguageSpec] = {
        var t: [SyntaxLanguage: LanguageSpec] = [:]

        // MARK: Swift
        var swift = LanguageSpec()
        swift.lineComments = cLineAndBlock.lines
        swift.blockComments = [BlockComment("/*", "*/", nests: true)]
        swift.strings = [tripleDouble, doubleQuote]
        swift.keywords = words(
            """
            associatedtype class deinit enum extension fileprivate func import init inout internal let open operator private precedencegroup \
            protocol public rethrows static struct subscript typealias var break case catch continue default defer do else fallthrough for guard \
            if in repeat return throw switch where while as await async is throws try actor any some each consume copy borrowing consuming \
            nonisolated isolated mutating nonmutating override final lazy weak unowned indirect convenience required optional dynamic get set \
            willSet didSet macro package sending
            """)
        swift.literals = words("true false nil self Self super")
        swift.types = words("Int Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 Float Double Bool String Character Substring Array Dictionary Set Optional Any AnyObject Void Never Result Data Date URL UUID")
        swift.declaresType = words("class struct enum protocol extension actor typealias associatedtype")
        swift.declaresFunction = words("func")
        swift.capitalizedAreTypes = true
        swift.prefixes = [0x40: .attribute]
        swift.directive = true
        swift.directiveAnywhere = true
        t[.swift] = swift

        // MARK: JavaScript, TypeScript
        var js = LanguageSpec()
        js.lineComments = cLineAndBlock.lines
        js.blockComments = cLineAndBlock.blocks
        js.strings = [doubleQuote, singleQuote, backtick]
        js.keywords = words(
            """
            async await break case catch class const continue debugger default delete do else export extends finally for from function if import in \
            instanceof let new of return static super switch this throw try typeof var void while with yield get set as
            """)
        js.literals = words("true false null undefined NaN Infinity")
        js.types = words("Array Object String Number Boolean Map Set Promise Symbol Date RegExp Error JSON Math console window document")
        js.declaresType = words("class")
        js.declaresFunction = words("function")
        js.capitalizedAreTypes = true
        js.identifiersMayStartWith = [0x24]
        js.identifierExtras = [0x24]
        js.prefixes = [0x40: .attribute]
        t[.javascript] = js

        var ts = js
        ts.keywords.formUnion(
            words(
                """
                abstract declare enum implements interface keyof namespace private protected public readonly type module infer is satisfies override \
                unique asserts accessor
                """))
        ts.types.formUnion(words("string number boolean any unknown never void object symbol bigint"))
        ts.declaresType.formUnion(words("interface enum type namespace"))
        t[.typescript] = ts

        // MARK: Python
        var py = LanguageSpec()
        py.lineComments = [Tokenizer.ascii("#")]
        py.strings = [tripleDouble, tripleSingle, doubleQuote, singleQuote]
        py.stringPrefixes = true
        py.keywords = words(
            """
            and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or \
            pass raise return try while with yield match case
            """)
        py.literals = words("True False None self cls")
        py.types = words("int float str bool list dict set tuple bytes bytearray object type complex frozenset range")
        py.functions = words("print len open isinstance enumerate zip map filter sorted sum min max abs input super")
        py.declaresType = words("class")
        py.declaresFunction = words("def")
        py.capitalizedAreTypes = true
        py.prefixes = [0x40: .attribute]
        t[.python] = py

        // MARK: JSON
        var json = LanguageSpec()
        json.lineComments = cLineAndBlock.lines  // JSON with comments
        json.blockComments = cLineAndBlock.blocks
        json.strings = [doubleQuote]
        json.stringKeys = true
        json.literals = words("true false null")
        t[.json] = json

        // MARK: YAML
        var yaml = LanguageSpec()
        yaml.lineComments = [Tokenizer.ascii("#")]
        yaml.commentNeedsBlankBefore = true
        yaml.strings = [doubleQuote, StringRule("'", escape: nil)]
        yaml.stringKeys = true
        yaml.keyColon = true
        yaml.literals = words("true false yes no on off null ~ True False Null")
        yaml.identifierExtras = [0x2D, 0x2E, 0x2F]
        yaml.prefixes = [0x26: .variable, 0x2A: .variable, 0x21: .meta]
        t[.yaml] = yaml

        // MARK: shell
        var sh = LanguageSpec()
        sh.lineComments = [Tokenizer.ascii("#")]
        sh.commentNeedsBlankBefore = true
        sh.strings = [doubleQuote, StringRule("'", escape: nil), StringRule("`")]
        sh.keywords = words(
            """
            if then else elif fi for while until do done case esac in function select time coproc return break continue exit local export readonly \
            declare typeset unset shift source alias set trap eval exec
            """)
        sh.functions = words(
            """
            echo printf cd pwd ls cat grep sed awk find mkdir rm cp mv chmod chown touch tar curl wget git sudo test read kill wait jobs head tail \
            sort uniq wc xargs ssh scp rsync make brew npm pnpm yarn pip python python3 node swift open which env true false
            """)
        sh.declaresFunction = words("function")
        sh.variableBraces = true
        sh.identifierExtras = [0x2D]
        t[.shell] = sh

        // MARK: C family
        var c = LanguageSpec()
        c.lineComments = cLineAndBlock.lines
        c.blockComments = cLineAndBlock.blocks
        c.strings = [doubleQuote, singleQuote]
        c.keywords = words(cFamilyKeywords)
        c.types = words("int char short long float double bool size_t ssize_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t uintptr_t FILE")
        c.literals = words("true false NULL nullptr")
        c.declaresType = words("struct union enum")
        c.directive = true
        c.includeAngles = true
        t[.c] = c

        var cpp = c
        cpp.keywords.formUnion(
            words(
                """
                class namespace template typename using new delete try catch throw public private protected virtual override final constexpr noexcept \
                explicit operator this friend mutable decltype static_cast dynamic_cast reinterpret_cast const_cast co_await co_return co_yield
                """))
        cpp.types.formUnion(words("string vector map set unique_ptr shared_ptr optional"))
        cpp.declaresType.formUnion(words("class namespace"))
        cpp.capitalizedAreTypes = true
        t[.cpp] = cpp

        var objc = cpp
        objc.keywords.formUnion(words("self super nil id SEL IMP BOOL YES NO @interface @implementation @end @property @protocol @selector"))
        objc.literals.formUnion(words("nil YES NO"))
        objc.prefixes = [0x40: .keyword]
        t[.objc] = objc

        var java = LanguageSpec()
        java.lineComments = cLineAndBlock.lines
        java.blockComments = cLineAndBlock.blocks
        java.strings = [tripleDouble, doubleQuote, singleQuote]
        java.keywords = words(
            """
            abstract assert break case catch class const continue default do else enum extends final finally for goto if implements import \
            instanceof interface native new package private protected public return static strictfp super switch synchronized this throw throws \
            transient try volatile while var record sealed permits yield fun val object when is as in out override open data
            """)
        java.types = words("boolean byte char double float int long short void String Object Integer Long Double List Map Set")
        java.literals = words("true false null")
        java.declaresType = words("class interface enum record object")
        java.capitalizedAreTypes = true
        java.prefixes = [0x40: .attribute]
        t[.java] = java

        var kotlin = java
        kotlin.keywords.formUnion(words("fun val var object companion init constructor suspend inline reified lateinit by typealias when"))
        kotlin.declaresFunction = words("fun")
        kotlin.types.formUnion(words("Int Long Double Float Boolean Unit Any Nothing Array"))
        t[.kotlin] = kotlin

        var cs = java
        cs.keywords.formUnion(
            words(
                """
                namespace using internal readonly ref out params virtual override sealed partial async await delegate event get set value is as in \
                foreach lock unsafe fixed checked unchecked operator implicit explicit
                """))
        cs.types.formUnion(words("bool string object decimal var dynamic sbyte byte ushort uint ulong"))
        cs.declaresType.formUnion(words("namespace struct interface"))
        t[.csharp] = cs

        // MARK: Go
        var go = LanguageSpec()
        go.lineComments = cLineAndBlock.lines
        go.blockComments = cLineAndBlock.blocks
        go.strings = [doubleQuote, backtick, singleQuote]
        go.keywords = words(
            "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var")
        go.types = words("int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr float32 float64 complex64 complex128 bool byte rune string error any")
        go.literals = words("true false nil iota")
        go.functions = words("make new len cap append copy delete close panic recover print println")
        go.declaresFunction = words("func")
        go.declaresType = words("type")
        go.capitalizedAreTypes = false
        t[.go] = go

        // MARK: Rust
        var rust = LanguageSpec()
        rust.lineComments = cLineAndBlock.lines
        rust.blockComments = [BlockComment("/*", "*/", nests: true)]
        rust.strings = [doubleQuote, singleQuote]
        rust.rustChars = true
        rust.keywords = words(
            """
            as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static \
            struct super trait type unsafe use where while union
            """)
        rust.types = words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box Rc Arc Self")
        rust.literals = words("true false self None Some Ok Err")
        rust.declaresFunction = words("fn")
        rust.declaresType = words("struct enum trait type union mod")
        rust.capitalizedAreTypes = true
        rust.macros = true
        rust.directive = true
        rust.attributeBrackets = true
        t[.rust] = rust

        // MARK: Ruby
        var ruby = LanguageSpec()
        ruby.lineComments = [Tokenizer.ascii("#")]
        ruby.commentNeedsBlankBefore = true
        ruby.strings = [doubleQuote, singleQuote, StringRule("`")]
        ruby.keywords = words(
            """
            alias and begin break case class def defined? do else elsif end ensure for if in module next not or redo rescue retry return self \
            super then undef unless until when while yield require require_relative include extend attr_accessor attr_reader attr_writer \
            private protected public raise lambda proc loop puts print
            """)
        ruby.literals = words("true false nil self")
        ruby.declaresFunction = words("def")
        ruby.declaresType = words("class module")
        ruby.capitalizedAreTypes = true
        ruby.prefixes = [0x40: .variable, 0x24: .variable, 0x3A: .literal]
        t[.ruby] = ruby

        // MARK: PHP, Lua, SQL
        var php = LanguageSpec()
        php.lineComments = [Tokenizer.ascii("//"), Tokenizer.ascii("#")]
        php.blockComments = cLineAndBlock.blocks
        php.strings = [doubleQuote, singleQuote]
        php.keywords = words(
            """
            abstract and as break case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach \
            endif endswitch endwhile extends final finally fn for foreach function global if implements include include_once instanceof \
            insteadof interface isset list match namespace new or print private protected public readonly require require_once return static \
            switch throw trait try unset use var while xor yield
            """)
        php.literals = words("true false null TRUE FALSE NULL")
        php.declaresFunction = words("function")
        php.declaresType = words("class interface trait")
        php.capitalizedAreTypes = true
        php.prefixes = [0x24: .variable]
        t[.php] = php

        var lua = LanguageSpec()
        lua.lineComments = [Tokenizer.ascii("--")]
        lua.blockComments = [BlockComment("--[[", "]]")]
        lua.strings = [StringRule("[[", close: "]]", escape: nil, multiline: true), doubleQuote, singleQuote]
        lua.keywords = words("and break do else elseif end for function goto if in local not or repeat return then until while")
        lua.literals = words("true false nil self")
        lua.declaresFunction = words("function")
        t[.lua] = lua

        var sql = LanguageSpec()
        sql.lineComments = [Tokenizer.ascii("--")]
        sql.blockComments = cLineAndBlock.blocks
        sql.strings = [StringRule("'", escape: nil, multiline: true), StringRule("\"", escape: nil)]
        sql.caseInsensitive = true
        sql.keywords = words(
            """
            select from where and or not in is null like between exists insert into values update set delete create alter drop table index view \
            database schema join inner left right outer full cross on as group by order having limit offset union all distinct case when then \
            else end primary key foreign references default constraint unique check with begin commit rollback transaction grant revoke \
            asc desc using returning if replace trigger function procedure
            """)
        sql.types = words("int integer bigint smallint tinyint serial varchar char text boolean bool date time timestamp datetime decimal numeric float double real blob json uuid")
        sql.literals = words("true false null")
        t[.sql] = sql

        // MARK: config files, Dockerfile, Makefile
        var ini = LanguageSpec()
        ini.lineComments = [Tokenizer.ascii("#"), Tokenizer.ascii(";")]
        ini.commentOnlyAtLineStart = true
        ini.strings = [doubleQuote, StringRule("'", escape: nil)]
        ini.keyEquals = true
        ini.sectionHeaders = true
        ini.literals = words("true false yes no on off null")
        ini.identifierExtras = [0x2D, 0x2E, 0x2F]
        t[.ini] = ini

        var docker = LanguageSpec()
        docker.lineComments = [Tokenizer.ascii("#")]
        docker.strings = [doubleQuote, StringRule("'", escape: nil)]
        docker.caseInsensitive = true
        docker.keywordsOnlyAtLineStart = true
        docker.keywords = words("from run cmd label maintainer expose env add copy entrypoint volume user workdir arg onbuild stopsignal healthcheck shell")
        docker.variableBraces = true
        t[.dockerfile] = docker

        var make = LanguageSpec()
        make.lineComments = [Tokenizer.ascii("#")]
        make.strings = [doubleQuote, StringRule("'", escape: nil)]
        make.keywordsOnlyAtLineStart = true
        make.keywords = words("include sinclude -include ifeq ifneq ifdef ifndef else endif define endef export unexport override vpath")
        make.targetColon = true
        make.variableParens = true
        make.variableBraces = true
        make.identifierExtras = [0x2D, 0x2E, 0x2F]
        make.prefixes = [0x2E: .meta]
        t[.makefile] = make

        return t
    }()
}
