// low level tokenizer

pub const Token = union(enum) {
    /// e.g. "--name"
    long: []const u8,
    /// e.g. "-f" or "-lA"
    short: [:0]const u8,
    /// e.g. "foo.txt" or "-"
    positional: [:0]const u8,
};

/// This is a low-level API implementing the rules of `std.cli` that don't require knowledge of the `Args` struct.
/// The intended usage is to call `Tokenizer.next` until a `Token.long` or `Token.short` expects a value,
/// then to call `Tokenizer.value` to get the value.
pub const Tokenizer = struct {
    state: union(enum) {
        none,
        value: [:0]const u8,
        positional_only,
    } = .none,
    remaining_argv: []const [:0]const u8,

    pub fn init(argv: []const [:0]const u8) Tokenizer {
        return .{ .remaining_argv = argv };
    }

    pub const NextError = error{
        IllegalToken,
        UnexpectedValue,
    };

    /// Parses the next element of argv as the start of an argument.
    /// The number of leading `'-'` characters and the tokenizer's state determine the type of returned token.
    ///
    /// When a `Token.long` is returned, any `"=<value>"` suffix of the argv element
    /// will be saved in the tokenizer state as a pending value, not included in the returned token.
    /// Calling `next` while there is a pending value results in `error.UnexpectedValue`.
    /// See `Tokenizer.value`.
    ///
    /// After an argv element equal to `"--"` has been encountered, all following argv elements returned as `Token.positional` tokens without any special parsing.
    /// The (first) `"--"` argv element itself is not returned.
    ///
    /// Returns `null` at the end of the argv array.
    ///
    /// The parsing rules are:
    ///
    /// 1. An element exactly equal to `"-"` is returned as a `Token.positional`.
    /// 2. An element exactly equal to `"--"` causes every following element to be returned as `Token.positional` tokens, and these parsing rules otherwise no longer apply. In addition, any call to `Tokenizer.value` in this state is forbidden.
    /// 3. An element matching the regex `"--[0-9A-Za-z][0-9A-Za-z-]*(=.*)?"` is returned as a `Token.long`, where the (possibly empty) string following any `=` becomes the pending value.
    /// 4. An element matching the regex `"-[0-9A-Za-z]+"` is returned as a `Token.short`.
    /// 5. An element otherwise starting with `"-"` results in `error.IllegalToken`.
    /// 6. Otherwise, the element is returned as a `Token.positional`.
    pub fn next(t: *Tokenizer) NextError!?Token {
        sw: switch (t.state) {
            .value => return error.UnexpectedValue,
            .positional_only => if (t.remaining_argv.len == 0) {
                return null;
            } else {
                defer t.remaining_argv = t.remaining_argv[1..];
                return .{ .positional = t.remaining_argv[0] };
            },
            .none => if (t.remaining_argv.len == 0) {
                return null;
            } else {
                const arg = t.remaining_argv[0];

                if (mem.startsWith(u8, arg, "--")) {
                    if (arg.len == 2) {
                        t.state = .positional_only;
                        t.remaining_argv = t.remaining_argv[1..];
                        continue :sw t.state;
                    }

                    switch (arg[2]) {
                        '0'...'9', 'A'...'Z', 'a'...'z' => {},
                        else => return error.IllegalToken,
                    }

                    const maybe_eql_pos: ?usize = for (arg[3..], 3..) |char, i| {
                        switch (char) {
                            '0'...'9', 'A'...'Z', 'a'...'z', '-' => {},
                            '=' => break i,
                            else => return error.IllegalToken,
                        }
                    } else null;

                    if (maybe_eql_pos) |pos| {
                        t.state = .{ .value = arg[pos + 1 ..] };
                        return .{ .long = arg[0..pos] };
                    } else {
                        t.remaining_argv = t.remaining_argv[1..];
                        return .{ .long = arg };
                    }
                } else if (mem.startsWith(u8, arg, "-")) {
                    if (arg.len == 1) {
                        t.remaining_argv = t.remaining_argv[1..];
                        return .{ .positional = arg };
                    }

                    for (arg[1..]) |short_char| {
                        switch (short_char) {
                            '0'...'9', 'A'...'Z', 'a'...'z' => {},
                            else => return error.IllegalToken,
                        }
                    }

                    t.remaining_argv = t.remaining_argv[1..];
                    return .{ .short = arg };
                } else {
                    t.remaining_argv = t.remaining_argv[1..];
                    return .{ .positional = arg };
                }
            },
        }
    }

    pub const ValueError = error{
        ExpectedValue,
    };

    /// If there is a pending value from `Tokenizer.next`, this function consumes and returns it.
    /// If the tokenizer is in the special `"--"` state described in `Tokenizer.next`, calling this function is forbidden.
    /// If the end of the argv array has been reached, returns `error.ExpectedValue`.
    /// Otherwise, the next element of argv is returned without any other special parsing.
    pub fn value(t: *Tokenizer) ValueError![:0]const u8 {
        switch (t.state) {
            .value => |v| {
                t.state = .none;
                t.remaining_argv = t.remaining_argv[1..];
                return v;
            },
            .none => {
                if (t.remaining_argv.len == 0) return error.ExpectedValue;
                defer t.remaining_argv = t.remaining_argv[1..];
                return t.remaining_argv[0];
            },
            .positional_only => unreachable,
        }
    }
};

// high level api

pub const ShortName = enum {
    // zig fmt: off
    @"0", @"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9",
    A, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
    a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z,
    // zig fmt: on
};

pub const ArgConfig = struct {
    /// Printed by --help for this argument in addition to type and default info.
    description: ?[]const u8 = null,
    /// A single-letter alias for this argument. Must be unique.
    /// Only allowed for named arguments.
    short: ?ShortName = null,
    /// A named argument name that resets this argument to its default.
    /// Must start with "--", and must be unique.
    /// Only allowed for named arguments with a default value of `null`, `false`, or `&.{}` for a slice of strings.
    clear: ?@EnumLiteral() = null,
};

pub fn Config(Args: type) type {
    const info = @typeInfo(Args).@"struct";

    const default: ArgConfig = .{};
    const attrs: std.lang.Type.Struct.FieldAttributes = .{
        .default_value_ptr = &default,
    };

    return struct {
        /// If null, the first arg will be used as the program name.
        prog: ?[]const u8 = null,
        /// Printed after the "Usage" line of the auto generated help text before the per-argument help.
        description: ?[]const u8 = null,
        /// see `ArgConfig`.
        args: @Struct(.auto, null, info.field_names, &@splat(ArgConfig), &@splat(attrs)) = .{},
    };
}

fn validName(name: []const u8) bool {
    std.debug.assert(name.len >= 1);

    switch (name[0]) {
        '0'...'9', 'A'...'Z', 'a'...'z' => {},
        else => return false,
    }

    for (name[1..]) |char| {
        switch (char) {
            '0'...'9', 'A'...'Z', 'a'...'z', '-' => {},
            else => return false,
        }
    }

    return true;
}

inline fn isAccumulator(T: type) bool {
    return T == []const []const u8 or T == []const [:0]const u8;
}

inline fn isStringType(T: type) bool {
    return T == []const u8 or T == [:0]const u8;
}

const ArgInfo = struct {
    field_names: []const [:0]const u8,
    field_types: []const type,
    field_attrs: []const std.lang.Type.Struct.FieldAttributes,

    named_args: []const [:0]const u8,
    NamedFieldEnum: type,

    positional_args: []const [:0]const u8,
    PositionalFieldEnum: type,

    AccumulatorArgLists: type,

    short_map: std.EnumMap(ShortName, [:0]const u8),
    ClearEnum: type,
    clear_map_ptr: *const anyopaque,

    inline fn clearMap(info: ArgInfo, ClearEnum: type) std.EnumMap(ClearEnum, [:0]const u8) {
        const clear_ptr: *const std.EnumMap(ClearEnum, [:0]const u8) = @ptrCast(@alignCast(info.clear_map_ptr));
        return clear_ptr.*;
    }
};

// for generating exhaustive enum types from just the field names
fn Enum(fields: []const []const u8) type {
    if (fields.len == 0)
        return enum {};

    const BackingInt = std.math.IntFittingRange(0, fields.len);
    return @Enum(
        BackingInt,
        .exhaustive,
        fields,
        &std.simd.iota(BackingInt, fields.len),
    );
}

inline fn getArgInfo(Args: type, comptime config: Config(Args)) ArgInfo {
    comptime {
        const info = @typeInfo(Args).@"struct";

        var found_positional_arg_field = false;
        var positional_arguments_have_defaults = false;
        var positional_start_idx: usize = info.field_names.len;

        var short_map: std.EnumMap(ShortName, [:0]const u8) = .{};
        var clear_names: []const [:0]const u8 = &.{};
        var clear_args: []const [:0]const u8 = &.{};

        var accumulator_args: []const [:0]const u8 = &.{};

        for (info.field_names, info.field_attrs, info.field_types, 0..) |name, attrs, T, i| {
            const default = attrs.defaultValue(T);
            const has_default = default != null;

            const arg_conf = @field(config.args, name);

            if (mem.startsWith(u8, name, "--")) {
                if (name.len == 2) @compileError("Invalid argument name: '--'");
                if (mem.eql(u8, name[2..], "help")) @compileError("Argument uses reserved name '--help'");
                if (found_positional_arg_field) @compileError("Named argument fields must come before positional ones");
                if (!validName(name[2..])) @compileError("Invalid argument name: '" ++ name ++ "'");

                if (arg_conf.clear) |clear| {
                    const c = @tagName(clear);
                    if (!mem.startsWith(u8, c, "--") or mem.eql(u8, c[2..], "help") or !validName(c[2..]))
                        @compileError("Invalid name '" ++ c ++ "' of clear option for argument '" ++ name ++ "'");

                    // we could also make sure there are no duplicates within clear_names
                    // but @Enum handles that for us with a good enough error message
                    // and we are already doing a lot of comptime
                    if (@hasField(Args, c)) {
                        @compileError("Clear option for argument '" ++ c ++ "' has the same name as argument '" ++ c ++ "'");
                    }

                    clear_names = clear_names ++ .{c};
                    clear_args = clear_args ++ .{name};
                }

                if (arg_conf.short) |short| {
                    if (short_map.fetchPut(short, name)) |previous_arg| {
                        @compileError("Duplicate short name '" ++ @tagName(short) ++ "' in arguments '" ++ previous_arg ++ "' and '" ++ name ++ "'");
                    }
                }
            } else {
                if (!found_positional_arg_field) {
                    found_positional_arg_field = true;
                    positional_start_idx = i;
                }
                if (!validName(name)) @compileError("Invalid argument name: '" ++ name ++ "'");
                if (!has_default and positional_arguments_have_defaults) @compileError(
                    "Positional argument '" ++ name ++ "' has no default value but comes after positional arguments with default values",
                );
                if (arg_conf.short != null) @compileError("Short name is set for positional argument '" ++ name ++ "'");
                if (arg_conf.clear != null) @compileError("Clear is set for positional argument '" ++ name ++ "'");
                if (has_default) positional_arguments_have_defaults = true;
            }

            const clear_error = "Clear option is set for unsupported type '" ++ @typeName(T) ++ "' for argument '" ++ name ++ "'";

            switch (@typeInfo(T)) {
                .int, .float => if (arg_conf.clear != null) @compileError(clear_error),
                .@"enum" => |e| if (e.field_names.len == 0)
                    @compileError("Enum type for argument '" ++ name ++ "' has no fields")
                else if (arg_conf.clear != null) @compileError(clear_error),
                .bool => if (found_positional_arg_field)
                    @compileError("Positional argument '" ++ name ++ "' is boolean")
                else if (default != false)
                    @compileError("Default value for boolean argument '" ++ name ++ "' is not false"),
                .optional => |o| {
                    // using std.meta.eql because `??[]T` does not support equality operators
                    if (!std.meta.eql(default, @as(T, null)))
                        @compileError("Default value for optional argument '" ++ name ++ " 'is not null");
                    switch (@typeInfo(o.child)) {
                        .int, .float => {},
                        .@"enum" => |e| if (e.field_names.len == 0)
                            @compileError("Optional enum type for argument '" ++ name ++ "' has no fields"),
                        .pointer => if (!isStringType(o.child))
                            @compileError("Optional pointer type for argument '" ++ name ++ "' is not '?[]const u8' or '?[:0]const u8'"),
                        else => @compileError("Invalid optional type '" ++ @typeName(T) ++ "' for argument '" ++ name ++ "'"),
                    }
                },
                .pointer => if (isAccumulator(T)) {
                    accumulator_args = accumulator_args ++ .{name};
                    if (found_positional_arg_field and i != info.field_names.len - 1)
                        @compileError("Accumulated string argument '" ++ name ++ "' is not the last field");
                    const valid_default = if (default) |d| d.len == 0 else false;
                    if (!valid_default) @compileError("Default value for accumulated string argument '" ++ name ++ "' is not &.{}");
                } else if (!isStringType(T))
                    @compileError("Invalid type '" ++ @typeName(T) ++ "' for argument '" ++ name ++ "'")
                else if (arg_conf.clear != null) @compileError(clear_error),
                else => @compileError("Invalid type '" ++ @typeName(T) ++ "' for argument '" ++ name ++ "'"),
            }
        }

        const ClearEnum = Enum(clear_names);
        var clear_map: std.EnumMap(ClearEnum, [:0]const u8) = .{};
        for (clear_names, clear_args) |clear, arg| {
            clear_map.put(@field(ClearEnum, clear), arg);
        }

        const copied_map = clear_map;

        return .{
            .field_names = info.field_names,
            .field_attrs = info.field_attrs,
            .field_types = info.field_types,

            .named_args = info.field_names[0..positional_start_idx],
            .NamedFieldEnum = Enum(info.field_names[0..positional_start_idx]),

            .positional_args = info.field_names[positional_start_idx..],
            .PositionalFieldEnum = Enum(info.field_names[positional_start_idx..]),

            .AccumulatorArgLists = @Struct(
                .auto,
                null,
                accumulator_args,
                &@splat(std.ArrayList([:0]const u8)),
                &@splat(.{
                    .default_value_ptr = &std.ArrayList([:0]const u8).empty,
                }),
            ),

            .short_map = short_map,

            .ClearEnum = ClearEnum,
            .clear_map_ptr = &copied_map,
        };
    }
}

const Defined = enum {
    defined,
    undefined,
};

fn DefinedArgStruct(Args: type) type {
    const info = @typeInfo(Args).@"struct";
    const attrs: std.lang.Type.Struct.FieldAttributes = .{
        .default_value_ptr = &Defined.undefined,
    };
    return @Struct(.auto, null, info.field_names, &@splat(Defined), &@splat(attrs));
}

pub const Diagnostic = union(enum) {
    missing_value: struct {
        argument: []const u8,
    },
    missing_argument: []const u8,
    unexpected_value: []const u8,
    illegal_token: []const u8,
    unknown_short_argument: u8,
    unknown_argument: []const u8,
    invalid_short_in_group: struct {
        argument: u8,
        group: []const u8,
    },
    failed_to_parse: []const u8,
    unknown_value: []const u8,
    too_many_arguments,

    pub fn format(d: Diagnostic, w: *Writer) Writer.Error!void {
        switch (d) {
            .missing_value => |m| try w.print("Missing value for argument {q}", .{m.argument}),
            .missing_argument => |a| try w.print("Argument {q} not specified", .{a}),
            .unexpected_value => |v| try w.print("Unexpected value {q}", .{v}),
            .illegal_token => |t| try w.print("Illegal token {q}", .{t}),
            .unknown_short_argument => |a| try w.print("Unknown short argument \"-{c}\"", .{a}),
            .unknown_argument => |a| try w.print("Unknown argument {q}", .{a}),
            .invalid_short_in_group => |c| try w.print("Invalid short argument \"{c}\" in group {q}", .{ c.argument, c.group }),
            .failed_to_parse => |v| try w.print("Failed to parse value {q}", .{v}),
            .unknown_value => |v| try w.print("Unknown value {q}", .{v}),
            .too_many_arguments => try w.print("Too many arguments", .{}),
        }
    }
};

pub const Error = Allocator.Error || error{
    HelpRequested,
    IncorrectUsage,
};

pub const ParseOptions = struct {
    /// Only written to when `error.IncorrectUsage` is returned.
    diagnostic: ?*Diagnostic = null,
    /// By default, the first argument will be treated as the program name when parsing and skipped.
    /// Set to false to prevent this.
    skip_first_arg: bool = true,
};

/// Parse command line arguments.
pub fn parse(
    arena: Allocator,
    /// Must be a struct whose fields represent the command line arguments.
    /// Field names must match the regex `(--)?[0-9A-Za-z][0-9A-Za-z-]*`.
    /// Fields that start with `--` are named arguments.
    /// Valid types for each field are the following
    ///
    /// 1. `[]const u8` or `[:0]const u8` - the value will be used as-is.
    /// 2. any enum with at least 1 tag
    /// 3. any integer or float type
    /// 4. `?T` where `T` is one of the forms 1-3. The value is set according to above,
    /// never to null, except by the clear option.
    /// 5. `bool` - The value is always set to true, except by the clear option.
    /// 6. `[]const []const u8` or `[]const [:0]const u8` - The values will be
    /// accumulated in the order they are encountered.
    ///
    /// If the field type is one of the forms 1-3, it may have a default value.
    /// If the field does not have a default value, the parser requires it to
    /// be specified at runtime.
    ///
    /// Positional arguments with default values must come after other positional
    /// argument fields. Only one positional argument may have a field type of form 6,
    /// and it must be the last field. Positional arguments may not have a type of
    /// form 5 `bool`.
    ///
    /// If the field type is one of the forms 4-6, the field *must* have a default value:
    /// `null` for form 4, `false` for form 5, `&.{}` for form 6.
    Args: type,
    comptime config: Config(Args),
    argv: []const [:0]const u8,
    opts: ParseOptions,
) Error!Args {
    const info = getArgInfo(Args, config);

    var result: Args = undefined;
    var defined: DefinedArgStruct(Args) = .{};

    var accumulator_arg_lists: info.AccumulatorArgLists = .{};

    inline for (info.field_names, info.field_attrs, info.field_types) |name, attrs, T| {
        if (attrs.defaultValue(T)) |default_value| {
            @field(result, name) = default_value;
            @field(defined, name) = .defined;
        }
    }

    const adjusted_argv = if (!opts.skip_first_arg)
        argv
    else if (argv.len > 0)
        argv[1..]
    else {
        if (opts.diagnostic) |d| {
            d.* = .{ .missing_argument = "argv0" };
        }
        return error.IncorrectUsage;
    };

    var t: Tokenizer = .init(adjusted_argv);
    var positional_idx: usize = 0;

    while (t.next() catch |err| {
        if (opts.diagnostic) |d| switch (err) {
            error.IllegalToken => d.* = .{ .illegal_token = t.remaining_argv[0] },
            error.UnexpectedValue => d.* = .{ .unexpected_value = t.state.value },
        };
        return error.IncorrectUsage;
    }) |token| {
        sw: switch (token) {
            .short => |short_arguments| {
                if (short_arguments.len == 2) {
                    // unreachable is guaranteed because the tokenizer guarantees that the short arguments have valid names
                    const short_name = std.meta.stringToEnum(ShortName, short_arguments[1..2]) orelse unreachable;
                    continue :sw .{
                        .long = info.short_map.get(short_name) orelse {
                            if (opts.diagnostic) |d| {
                                d.* = .{ .unknown_short_argument = short_arguments[1] };
                            }
                            return error.IncorrectUsage;
                        },
                    };
                }

                for (short_arguments[1..]) |short_argument| {
                    const short_name = std.meta.stringToEnum(ShortName, &.{short_argument}) orelse unreachable;
                    const long_name_str = info.short_map.get(short_name) orelse {
                        if (opts.diagnostic) |d| {
                            d.* = .{ .unknown_short_argument = short_argument };
                        }
                        return error.IncorrectUsage;
                    };
                    const long_name_enum = std.meta.stringToEnum(info.NamedFieldEnum, long_name_str) orelse unreachable;
                    switch (long_name_enum) {
                        inline else => |comptime_long_name_enum| {
                            const long_name = @tagName(comptime_long_name_enum);
                            if (@FieldType(Args, long_name) != bool) {
                                if (opts.diagnostic) |d| {
                                    d.* = .{ .invalid_short_in_group = .{
                                        .argument = short_argument,
                                        .group = short_arguments,
                                    } };
                                }
                                return error.IncorrectUsage;
                            }
                            @field(result, long_name) = true;
                        },
                    }
                }
            },
            .long => |long_name_str| {
                if (mem.eql(u8, long_name_str, "--help")) {
                    return error.HelpRequested;
                }

                if (std.meta.stringToEnum(info.ClearEnum, long_name_str)) |clear_enum| {
                    const clear_map = info.clearMap(info.ClearEnum);
                    switch (clear_enum) {
                        inline else => |comptime_clear| {
                            const cleared_argument_name = comptime clear_map.getAssertContains(comptime_clear);
                            const Type = @FieldType(Args, cleared_argument_name);

                            switch (@typeInfo(Type)) {
                                .bool => @field(result, cleared_argument_name) = false,
                                .optional => @field(result, cleared_argument_name) = null,
                                // can only be an accumulator
                                .pointer => @field(accumulator_arg_lists, cleared_argument_name).clearRetainingCapacity(),
                                else => comptime unreachable,
                            }
                        },
                    }
                    break :sw;
                }

                const long_name_enum = std.meta.stringToEnum(info.NamedFieldEnum, long_name_str) orelse {
                    if (opts.diagnostic) |d| {
                        d.* = .{ .unknown_argument = long_name_str };
                    }
                    return error.IncorrectUsage;
                };
                switch (long_name_enum) {
                    inline else => |comptime_long_name_enum| {
                        const argument_name = @tagName(comptime_long_name_enum);
                        const Type = @FieldType(Args, argument_name);

                        if (Type == bool) {
                            @field(result, argument_name) = true;
                            // bools must have a default so no need to say the argument is defined
                            break :sw;
                        }

                        const value = t.value() catch {
                            if (opts.diagnostic) |d| {
                                d.* = .{ .missing_value = .{ .argument = argument_name } };
                            }
                            return error.IncorrectUsage;
                        };

                        switch (@typeInfo(Type)) {
                            .int => @field(result, argument_name) = std.fmt.parseInt(Type, value, 0) catch {
                                if (opts.diagnostic) |d| {
                                    d.* = .{ .failed_to_parse = value };
                                }
                                return error.IncorrectUsage;
                            },
                            .float => @field(result, argument_name) = std.fmt.parseFloat(Type, value) catch {
                                if (opts.diagnostic) |d| {
                                    d.* = .{ .failed_to_parse = value };
                                }
                                return error.IncorrectUsage;
                            },
                            .@"enum" => @field(result, argument_name) = std.meta.stringToEnum(Type, value) orelse {
                                if (opts.diagnostic) |d| {
                                    d.* = .{ .unknown_value = value };
                                }
                                return error.IncorrectUsage;
                            },
                            .pointer => if (isAccumulator(Type)) {
                                try @field(accumulator_arg_lists, argument_name).append(arena, value);
                            } else {
                                @field(result, argument_name) = value;
                            },
                            .optional => |o| {
                                switch (@typeInfo(o.child)) {
                                    .int => @field(result, argument_name) = std.fmt.parseInt(o.child, value, 0) catch {
                                        if (opts.diagnostic) |d| {
                                            d.* = .{ .failed_to_parse = value };
                                        }
                                        return error.IncorrectUsage;
                                    },
                                    .float => @field(result, argument_name) = std.fmt.parseFloat(o.child, value) catch {
                                        if (opts.diagnostic) |d| {
                                            d.* = .{ .failed_to_parse = value };
                                        }
                                        return error.IncorrectUsage;
                                    },
                                    .@"enum" => @field(result, argument_name) = std.meta.stringToEnum(o.child, value) orelse {
                                        if (opts.diagnostic) |d| {
                                            d.* = .{ .unknown_value = value };
                                        }
                                        return error.IncorrectUsage;
                                    },
                                    .pointer => @field(result, argument_name) = value,
                                    else => comptime unreachable,
                                }
                            },
                            else => comptime unreachable,
                        }
                        @field(defined, argument_name) = .defined;
                    },
                }
            },
            .positional => |value| if (info.positional_args.len > 0) {
                switch (positional_idx) {
                    inline 0...info.positional_args.len - 1 => |i| {
                        const argument_name = info.positional_args[i];
                        const Type = @FieldType(Args, argument_name);

                        switch (@typeInfo(Type)) {
                            .int => {
                                @field(result, argument_name) = std.fmt.parseInt(Type, value, 0) catch {
                                    if (opts.diagnostic) |d| {
                                        d.* = .{ .failed_to_parse = value };
                                    }
                                    return error.IncorrectUsage;
                                };
                            },
                            .float => {
                                @field(result, argument_name) = std.fmt.parseFloat(Type, value) catch {
                                    if (opts.diagnostic) |d| {
                                        d.* = .{ .failed_to_parse = value };
                                    }
                                    return error.IncorrectUsage;
                                };
                            },
                            .@"enum" => {
                                @field(result, argument_name) = std.meta.stringToEnum(Type, value) orelse {
                                    if (opts.diagnostic) |d| {
                                        d.* = .{ .unknown_value = value };
                                    }
                                    return error.IncorrectUsage;
                                };
                            },
                            .pointer => if (isAccumulator(Type))
                                try @field(accumulator_arg_lists, argument_name).append(arena, value)
                            else {
                                @field(result, argument_name) = value;
                            },
                            .optional => |o| switch (@typeInfo(o.child)) {
                                .int => {
                                    @field(result, argument_name) = std.fmt.parseInt(o.child, value, 0) catch {
                                        if (opts.diagnostic) |d| {
                                            d.* = .{ .failed_to_parse = value };
                                        }
                                        return error.IncorrectUsage;
                                    };
                                },
                                .float => {
                                    @field(result, argument_name) = std.fmt.parseFloat(o.child, value) catch {
                                        if (opts.diagnostic) |d| {
                                            d.* = .{ .failed_to_parse = value };
                                        }
                                        return error.IncorrectUsage;
                                    };
                                },
                                .@"enum" => {
                                    @field(result, argument_name) = std.meta.stringToEnum(o.child, value) orelse {
                                        if (opts.diagnostic) |d| {
                                            d.* = .{ .unknown_value = d };
                                        }
                                        return error.IncorrectUsage;
                                    };
                                },
                                .pointer => @field(result, argument_name) = value,
                                else => comptime unreachable,
                            },
                            else => comptime unreachable,
                        }
                        @field(defined, argument_name) = .defined;

                        if (!isAccumulator(Type)) {
                            positional_idx += 1;
                        }
                    },
                    info.positional_args.len => {
                        if (opts.diagnostic) |d| {
                            d.* = .too_many_arguments;
                        }
                        return error.IncorrectUsage;
                    },
                    else => unreachable,
                }
            } else {
                if (opts.diagnostic) |d| {
                    d.* = .{ .unknown_argument = value };
                }
                return error.IncorrectUsage;
            },
        }
    }

    inline for (info.field_names) |arg| {
        if (@field(defined, arg) == .undefined) {
            if (opts.diagnostic) |d| {
                d.* = .{ .missing_argument = arg };
            }
            return error.IncorrectUsage;
        }
    }

    inline for (@typeInfo(info.AccumulatorArgLists).@"struct".field_names) |arg| {
        @field(result, arg) = try @field(accumulator_arg_lists, arg).toOwnedSlice(arena);
    }

    return result;
}

fn printEnumVariants(writer: *Writer, comptime info: std.lang.Type.Enum) Writer.Error!void {
    try writer.print("{{", .{});
    for (info.field_names, 0..) |name, i| {
        if (i > 0) {
            try writer.print("|", .{});
        }
        try writer.print("{s}", .{name});
    }
    try writer.print("}}", .{});
}

/// Prints an auto generated help message for arguments.
/// Only uses exe_name if config.prog is null and is recommended to be set to argv[0].
pub fn printUsage(writer: *Writer, Args: type, comptime config: Config(Args), exe_name: []const u8) Writer.Error!void {
    const info = getArgInfo(Args, config);

    try writer.print("Usage: {s}", .{config.prog orelse exe_name});

    if (info.named_args.len > 0) {
        try writer.print(" [options]", .{});
    }

    inline for (info.positional_args, info.named_args.len..) |positional_arg, i| {
        const is_optional = info.field_attrs[i].default_value_ptr != null;
        try writer.print(" ", .{});
        if (is_optional) {
            try writer.print("[", .{});
        }
        try writer.print("{s}", .{positional_arg});
        if (isAccumulator(@FieldType(Args, positional_arg))) {
            try writer.print("...", .{});
        }
        if (is_optional) {
            try writer.print("]", .{});
        }
    }

    try writer.print("\n\n", .{});

    if (config.description) |desc| {
        try writer.print("{s}\n\n", .{desc});
    }

    if (info.named_args.len > 0) {
        try writer.print("Options:\n", .{});
    }
    inline for (info.named_args, 0..) |option, i| {
        const conf = @field(config.args, option);
        const Type = @FieldType(Args, option);

        try writer.print("  ", .{});

        try writer.print("{s}", .{option});

        if (conf.short) |short| {
            try writer.print(", -{t}", .{short});
        }

        switch (@typeInfo(Type)) {
            .int => try writer.print(" <int>", .{}),
            .float => try writer.print(" <float>", .{}),
            .pointer => try writer.print(" <str>", .{}),
            .@"enum" => |e| {
                try writer.print(" ", .{});
                try printEnumVariants(writer, e);
            },
            .optional => |o| switch (@typeInfo(o.child)) {
                .int => try writer.print(" <int>", .{}),
                .float => try writer.print(" <float>", .{}),
                .pointer => try writer.print(" <str>", .{}),
                .@"enum" => |e| {
                    try writer.print(" ", .{});
                    try printEnumVariants(writer, e);
                },
                else => comptime unreachable,
            },
            .bool => {},
            else => comptime unreachable,
        }

        if (conf.clear) |clear| {
            try writer.print(", {t}", .{clear});
        }

        try writer.print("\n", .{});

        if (conf.description) |desc| {
            var lines = mem.splitScalar(u8, desc, '\n');
            while (lines.next()) |line| {
                try writer.print("    {s}\n", .{line});
            }
        }

        if (isAccumulator(Type)) {
            try writer.print("    Can be specified multiple times\n", .{});
        } else if (Type != bool and @typeInfo(Type) != .optional) {
            if (info.field_attrs[i].defaultValue(Type)) |default| {
                try writer.print("    Default: ", .{});
                switch (@typeInfo(Type)) {
                    .int, .float => try writer.print("{}", .{default}),
                    .pointer => try writer.print("{q}", .{default}),
                    .@"enum" => try writer.print("'{t}'", .{default}),
                    else => comptime unreachable,
                }
                try writer.print("\n", .{});
            } else {
                try writer.print("    Required\n", .{});
            }
        }

        try writer.print("\n", .{});
    }

    if (info.positional_args.len > 0) {
        try writer.print("Arguments:\n", .{});
    }
    inline for (info.positional_args, info.named_args.len..) |arg, i| {
        const conf = @field(config.args, arg);
        const Type = @FieldType(Args, arg);

        const is_accumulator = isAccumulator(Type);

        if (is_accumulator) {
            try writer.print("  {s}...\n", .{arg});
        } else {
            try writer.print("  {s}: ", .{arg});
            switch (@typeInfo(Type)) {
                .int => try writer.print("<int>", .{}),
                .float => try writer.print("<float>", .{}),
                .pointer => try writer.print("<str>", .{}),
                .@"enum" => |e| try printEnumVariants(writer, e),
                .optional => |o| switch (@typeInfo(o.child)) {
                    .int => try writer.print("<int>", .{}),
                    .float => try writer.print("<float>", .{}),
                    .pointer => try writer.print("<str>", .{}),
                    .@"enum" => |e| try printEnumVariants(writer, e),
                    else => comptime unreachable,
                },
                else => comptime unreachable,
            }
            try writer.print("\n", .{});
        }

        if (conf.description) |desc| {
            var lines = mem.splitScalar(u8, desc, '\n');
            while (lines.next()) |line| {
                try writer.print("    {s}\n", .{line});
            }
        }

        if (!is_accumulator and @typeInfo(Type) != .optional) {
            if (info.field_attrs[i].defaultValue(Type)) |default| {
                try writer.print("    Default: ", .{});
                switch (@typeInfo(Type)) {
                    .int, .float => try writer.print("{}", .{default}),
                    .pointer => try writer.print("{q}", .{default}),
                    .@"enum" => try writer.print("{t}", .{default}),
                    else => comptime unreachable,
                }
                try writer.print("\n", .{});
            } else {
                try writer.print("    Required\n", .{});
            }
        }

        try writer.print("\n", .{});
    }
}

// checks if a value is equal to the default value of an argument
// only supports those cases
fn eqlDefault(T: type, value: T, comptime default: T) bool {
    switch (@typeInfo(T)) {
        .bool => return !value,
        .int, .float, .@"enum" => return value == default,
        .optional => return value == null,
        .pointer => return if (isAccumulator(T))
            value.len == 0
        else
            mem.eql(u8, value, default),
        else => comptime unreachable,
    }
}

fn appendArg(
    arena: Allocator,
    list: *std.ArrayList([:0]const u8),
    value: anytype,
    // `null` for positional arguments
    comptime maybe_arg_name: ?[:0]const u8,
) Allocator.Error!void {
    const T = @TypeOf(value);

    if (isAccumulator(T)) {
        if (maybe_arg_name) |name| {
            for (value) |slice| {
                const null_terminated = try arena.printSentinel("{s}={s}", .{ name, slice }, 0);
                try list.append(arena, null_terminated);
            }
        } else if (T == []const [:0]const u8) {
            try list.appendSlice(arena, value);
        } else {
            // add null terminator to strings in an accumulator that contains non null terminated strings
            for (value) |string| {
                const null_terminated = try arena.dupeSentinel(u8, string, 0);
                try list.append(arena, null_terminated);
            }
        }

        return;
    }

    if (T == bool) {
        std.debug.assert(value);
        try list.append(arena, maybe_arg_name orelse comptime unreachable);
        return;
    }

    var aw: Writer.Allocating = .init(arena);
    if (maybe_arg_name) |name| {
        aw.writer.print("{s}=", .{name}) catch return error.OutOfMemory;
    }

    switch (@typeInfo(T)) {
        .int, .float => aw.writer.print("{}", .{value}) catch return error.OutOfMemory,
        .@"enum" => aw.writer.print("{t}", .{value}) catch return error.OutOfMemory,
        .pointer => aw.writer.print("{s}", .{value}) catch return error.OutOfMemory,
        .optional => |o| switch (@typeInfo(o.child)) {
            .int, .float => aw.writer.print("{}", .{value orelse unreachable}) catch return error.OutOfMemory,
            .@"enum" => aw.writer.print("{t}", .{value orelse unreachable}) catch return error.OutOfMemory,
            .pointer => aw.writer.print("{s}", .{value orelse unreachable}) catch return error.OutOfMemory,
            else => comptime unreachable,
        },
        else => comptime unreachable,
    }

    const str = try aw.toOwnedSliceSentinel(0);
    try list.append(arena, str);
}

pub const ArgStringError = Allocator.Error || error{
    /// Returned if a positional argument has a non-default value following an optional positional argument with a `null` value.
    /// Such a a state is not possible to represent in an arg string.
    InvalidState,
};

/// Effectively the reverse of `parse`
pub fn getArgStrings(arena: Allocator, argv0: [:0]const u8, args: anytype) ArgStringError![]const [:0]const u8 {
    const Args = @TypeOf(args);
    const info = @typeInfo(Args).@"struct";

    comptime var past_last_named = false;
    var stop_positionals = false;

    comptime var at_positional_defaults = false;
    var positional_cutoff: ?usize = null;

    var list: std.ArrayList([:0]const u8) = .empty;
    try list.append(arena, argv0);

    inline for (info.field_names, info.field_attrs, info.field_types) |arg_name, attrs, T| {
        if (!past_last_named and !comptime mem.startsWith(u8, arg_name, "--")) {
            // the '--' pseudo argument
            try list.append(arena, "--");
            past_last_named = true;
        }

        const value = @field(args, arg_name);
        if (attrs.defaultValue(T)) |default| {
            if (past_last_named) {
                if (!at_positional_defaults) {
                    positional_cutoff = list.items.len;
                    at_positional_defaults = true;
                }

                if (stop_positionals and !eqlDefault(T, value, default)) {
                    return error.InvalidState;
                } else if (@typeInfo(T) == .optional and eqlDefault(T, value, default)) {
                    stop_positionals = true;
                } else if (!stop_positionals) {
                    try appendArg(arena, &list, value, null);
                    if (!eqlDefault(T, value, default)) {
                        positional_cutoff = list.items.len;
                    }
                }
            } else if (!eqlDefault(T, value, default)) {
                try appendArg(arena, &list, value, arg_name);
            }
        } else if (past_last_named) {
            try appendArg(arena, &list, value, null);
        } else {
            try appendArg(arena, &list, value, arg_name);
        }
    }

    if (positional_cutoff) |len| {
        list.items.len = len;
    }

    return try list.toOwnedSlice(arena);
}

pub fn fromInit(init: *const std.process.Init, Args: type, config: Config(Args)) Args {
    const arena = init.arena.allocator();
    const argv = init.minimal.args.toSlice(arena) catch std.process.fatal("Out of memory", .{});
    var diagnostic: Diagnostic = undefined;
    return parse(arena, Args, config, argv, .{
        .diagnostic = &diagnostic,
    }) catch |err| {
        const exit_code: u8 = switch (err) {
            error.HelpRequested => 0,
            error.IncorrectUsage => 1,
            error.OutOfMemory => std.process.fatal("Out of memory", .{}),
        };

        // no need to reset it other than good practice
        const prev = init.io.swapCancelProtection(.blocked);
        defer _ = init.io.swapCancelProtection(prev);

        var buf: [4096]u8 = undefined;
        var stderr = init.io.lockStderr(&buf, null) catch |err2| switch (err2) {
            error.Canceled => unreachable,
        };
        const terminal = stderr.terminal();
        if (argv.len > 0) {
            printUsage(terminal.writer, Args, config, argv[0]) catch {};
        }
        if (err == error.IncorrectUsage) {
            terminal.setColor(.bold) catch {};
            terminal.setColor(.red) catch {};
            terminal.writer.print("error", .{}) catch {};
            terminal.setColor(.reset) catch {};
            terminal.setColor(.dim) catch {};
            terminal.setColor(.bold) catch {};
            terminal.writer.print(": ", .{}) catch {};
            terminal.setColor(.reset) catch {};
            terminal.writer.print("{f}\n", .{diagnostic}) catch {};
        }
        init.io.unlockStderr();

        std.process.exit(exit_code);
    };
}

// tests

test parse {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const Args = struct {
        @"--output": [:0]const u8 = "-",
        @"--format": enum { json, csv },
        @"--verbose": bool = false,
        input: []const u8,
        @"additional-inputs": []const []const u8 = &.{},
    };

    const config: Config(Args) = .{
        .description = "performs a task",
        .args = .{
            .@"--output" = .{
                .description = "default is stdout",
                .short = .o,
            },
            .@"--verbose" = .{
                .clear = .@"--quiet",
            },
        },
    };

    var diagnostic: Diagnostic = undefined;
    const args = try parse(arena.allocator(), Args, config, &.{
        "exe",
        "--format=json",
        "<input>",
        "-o",
        "outfile",
        "additional input 1",
        "--verbose",
        "additional input 2",
        "--quiet",
    }, .{ .diagnostic = &diagnostic });

    const expected: Args = .{
        .@"--output" = "outfile",
        .@"--format" = .json,
        .@"--verbose" = false,
        .input = "<input>",
        .@"additional-inputs" = &.{
            "additional input 1",
            "additional input 2",
        },
    };

    try testing.expectEqualDeep(expected, args);
}

test printUsage {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const Args = struct {
        @"--output": [:0]const u8 = "-",
        @"--format": enum { json, csv },
        @"--verbose": bool = false,
        input: []const u8,
        @"additional-inputs": []const []const u8 = &.{},
    };

    const config: Config(Args) = .{
        .description = "performs a task",
        .args = .{
            .@"--output" = .{
                .description = "default is stdout",
                .short = .o,
            },
            .@"--verbose" = .{
                .clear = .@"--quiet",
            },
        },
    };

    var help_writer: Writer.Allocating = .init(arena.allocator());
    try printUsage(&help_writer.writer, Args, config, "exe");

    try testing.expectEqualStrings(
        \\Usage: exe [options] input [additional-inputs...]
        \\
        \\performs a task
        \\
        \\Options:
        \\  --output, -o <str>
        \\    default is stdout
        \\    Default: "-"
        \\
        \\  --format {json|csv}
        \\    Required
        \\
        \\  --verbose, --quiet
        \\
        \\Arguments:
        \\  input: <str>
        \\    Required
        \\
        \\  additional-inputs...
        \\
        \\
    ,
        help_writer.written(),
    );
}

test getArgStrings {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const Args = struct {
        @"--output": [:0]const u8 = "-",
        @"--format": enum { json, csv },
        @"--verbose": bool = false,
        input: []const u8,
        @"additional-inputs": []const []const u8 = &.{},
    };

    const parsed: Args = .{
        .@"--output" = "outfile",
        .@"--format" = .json,
        .@"--verbose" = false,
        .input = "<input>",
        .@"additional-inputs" = &.{
            "additional input 1",
            "additional input 2",
        },
    };

    const arg_str = try getArgStrings(arena.allocator(), "exe", parsed);
    const expected_arg_str: []const []const u8 = &.{
        "exe",
        "--output=outfile",
        "--format=json",
        "--",
        "<input>",
        "additional input 1",
        "additional input 2",
    };

    try testing.expectEqualDeep(expected_arg_str, arg_str);
}

test {
    std.testing.refAllDecls(@This());
}

const std = @import("std");
const mem = std.mem;
const testing = std.testing;
const Allocator = mem.Allocator;
const Writer = std.Io.Writer;
