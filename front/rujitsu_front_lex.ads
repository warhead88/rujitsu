with Rujitsu_Types; use Rujitsu_Types;

--  SPARK Silver+ lexer for Mini-SPARK v0 (Ada SPARK subset).
--  Fixed-capacity, heap-free, case-insensitive identifier/keyword recognition,
--  decimal and based integer literals, and explicit rejection of forbidden keywords.
package Rujitsu_Front_Lex with SPARK_Mode, Pure is

   Max_Tokens    : constant := 16_384;
   Max_Ident_Len : constant := 80;

   subtype Token_Count_T is Natural range 0 .. Max_Tokens;
   subtype Token_Index   is Natural range 0 .. Max_Tokens - 1;
   subtype Ident_Len_T   is Natural range 0 .. Max_Ident_Len;
   subtype Ident_String  is String (1 .. Max_Ident_Len);

   type Ident_Name is record
      Len  : Ident_Len_T  := 0;
      Text : Ident_String := (others => ' ');
   end record;

   Empty_Ident : constant Ident_Name := (Len => 0, Text => (others => ' '));

   function Make_Ident (S : String) return Ident_Name
   with Pre => S'Length <= Max_Ident_Len;

   function Same_Ident (A, B : Ident_Name) return Boolean is
     (A.Len = B.Len and then A.Text (1 .. A.Len) = B.Text (1 .. B.Len));

   type Token_Kind is
     (Tok_EOF,
      Tok_Ident,
      Tok_Int_Lit,
      Tok_String_Lit,
      --  Keywords (Mini-SPARK v0)
      Kw_Package, Kw_Body, Kw_Is, Kw_Begin, Kw_End, Kw_Declare,
      Kw_With, Kw_Use, Kw_Private,
      Kw_Array, Kw_Of, Kw_Record, Kw_Type, Kw_Subtype, Kw_Mod, Kw_Range, Kw_New, Kw_Constant,
      Kw_Function, Kw_Procedure, Kw_Return, Kw_In, Kw_Out,
      Kw_If, Kw_Then, Kw_Elsif, Kw_Else,
      Kw_Loop, Kw_While, Kw_For, Kw_Reverse, Kw_Exit, Kw_When,
      Kw_Case, Kw_Others, Kw_Null, Kw_Pragma,
      Kw_And, Kw_Or, Kw_Xor, Kw_Not, Kw_Rem, Kw_Abs,
      Kw_True, Kw_False,
      --  Forbidden Ada keywords (explicitly rejected by Mini-SPARK v0)
      Tok_Forbidden,
      --  Operators & punctuation
      Tok_Plus, Tok_Minus, Tok_Star, Tok_Slash, Tok_StarStar,
      Tok_Eq, Tok_Ne, Tok_Lt, Tok_Le, Tok_Gt, Tok_Ge,
      Tok_Assign, Tok_Arrow, Tok_DotDot, Tok_Bar,
      Tok_LParen, Tok_RParen, Tok_Comma, Tok_Semi, Tok_Colon, Tok_Tick, Tok_Dot);

   type Token is record
      Kind    : Token_Kind := Tok_EOF;
      Ident   : Ident_Name := Empty_Ident;
      Int_Val : U32        := 0;
      Line    : Positive   := 1;
      Column  : Positive   := 1;
   end record;

   type Token_Array is array (Token_Index) of Token;

   type Token_Stream is record
      Count  : Token_Count_T := 0;
      Tokens : Token_Array   := (others => <>);
   end record;

   type Lex_Status is
     (Lex_OK,
      Lex_Too_Many_Tokens,
      Lex_Ident_Too_Long,
      Lex_Bad_Int_Literal,
      Lex_String_Too_Long,
      Lex_Unterminated_String,
      Lex_Unexpected_Char);

   procedure Tokenize
     (Src      : String;
      Stream   : out Token_Stream;
      Status   : out Lex_Status;
      Err_Line : out Positive;
      Err_Col  : out Positive)
   with
     Pre  => Src'Length <= 65_536 and then Src'Last < Integer'Last,
     Post =>
       (if Status = Lex_OK then
          Stream.Count >= 1
          and then Stream.Tokens (Stream.Count - 1).Kind = Tok_EOF);

end Rujitsu_Front_Lex;
