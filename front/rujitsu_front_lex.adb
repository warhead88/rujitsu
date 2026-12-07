package body Rujitsu_Front_Lex with SPARK_Mode is

   function To_Upper (C : Character) return Character is
     (if C in 'a' .. 'z' then Character'Val (Character'Pos (C) - 32) else C);

   function Is_Alpha (C : Character) return Boolean is
     (C in 'A' .. 'Z' | 'a' .. 'z');

   function Is_Digit (C : Character) return Boolean is
     (C in '0' .. '9');

   function Is_Ident_Char (C : Character) return Boolean is
     (Is_Alpha (C) or else Is_Digit (C) or else C = '_');

   procedure Bump_Col (Col : in out Positive) is
   begin
      if Col < Positive'Last then
         Col := Col + 1;
      end if;
   end Bump_Col;

   function Make_Ident (S : String) return Ident_Name is
      Res : Ident_Name := Empty_Ident;
   begin
      Res.Len := S'Length;
      for I in 0 .. S'Length - 1 loop
         Res.Text (I + 1) := To_Upper (S (S'First + I));
      end loop;
      return Res;
   end Make_Ident;

   function Digit_Value (C : Character) return Integer is
   begin
      if C in '0' .. '9' then
         return Character'Pos (C) - Character'Pos ('0');
      elsif C in 'A' .. 'F' then
         return 10 + (Character'Pos (C) - Character'Pos ('A'));
      elsif C in 'a' .. 'f' then
         return 10 + (Character'Pos (C) - Character'Pos ('a'));
      else
         return -1;
      end if;
   end Digit_Value;

   function Classify_Word (Name : Ident_Name) return Token_Kind is
      S : constant String := Name.Text (1 .. Name.Len);
   begin
      if    S = "PACKAGE"   then return Kw_Package;
      elsif S = "BODY"      then return Kw_Body;
      elsif S = "IS"        then return Kw_Is;
      elsif S = "DECLARE"   then return Kw_Declare;
      elsif S = "BEGIN"     then return Kw_Begin;
      elsif S = "END"       then return Kw_End;
      elsif S = "WITH"      then return Kw_With;
      elsif S = "USE"       then return Kw_Use;
      elsif S = "PRIVATE"   then return Kw_Private;
      elsif S = "ARRAY"     then return Kw_Array;
      elsif S = "OF"        then return Kw_Of;
      elsif S = "RECORD"    then return Kw_Record;
      elsif S = "TYPE"      then return Kw_Type;
      elsif S = "SUBTYPE"   then return Kw_Subtype;
      elsif S = "MOD"       then return Kw_Mod;
      elsif S = "RANGE"     then return Kw_Range;
      elsif S = "NEW"       then return Kw_New;
      elsif S = "CONSTANT"  then return Kw_Constant;
      elsif S = "FUNCTION"  then return Kw_Function;
      elsif S = "PROCEDURE" then return Kw_Procedure;
      elsif S = "RETURN"    then return Kw_Return;
      elsif S = "IN"        then return Kw_In;
      elsif S = "OUT"       then return Kw_Out;
      elsif S = "IF"        then return Kw_If;
      elsif S = "THEN"      then return Kw_Then;
      elsif S = "ELSIF"     then return Kw_Elsif;
      elsif S = "ELSE"      then return Kw_Else;
      elsif S = "LOOP"      then return Kw_Loop;
      elsif S = "WHILE"     then return Kw_While;
      elsif S = "FOR"       then return Kw_For;
      elsif S = "REVERSE"   then return Kw_Reverse;
      elsif S = "EXIT"      then return Kw_Exit;
      elsif S = "WHEN"      then return Kw_When;
      elsif S = "CASE"      then return Kw_Case;
      elsif S = "OTHERS"    then return Kw_Others;
      elsif S = "NULL"      then return Kw_Null;
      elsif S = "PRAGMA"    then return Kw_Pragma;
      elsif S = "AND"       then return Kw_And;
      elsif S = "OR"        then return Kw_Or;
      elsif S = "XOR"       then return Kw_Xor;
      elsif S = "NOT"       then return Kw_Not;
      elsif S = "REM"       then return Kw_Rem;
      elsif S = "ABS"       then return Kw_Abs;
      elsif S = "TRUE"      then return Kw_True;
      elsif S = "FALSE"     then return Kw_False;
      elsif S = "RAISE" or else S = "EXCEPTION" or else S = "ACCESS"
        or else S = "TASK" or else S = "PROTECTED" or else S = "TAGGED"
        or else S = "GENERIC" or else S = "DIGITS" or else S = "DELTA"
        or else S = "ACCEPT" or else S = "SELECT" or else S = "ABORT"
        or else S = "DELAY" or else S = "GOTO" or else S = "ALL"
      then
         return Tok_Forbidden;
      else
         return Tok_Ident;
      end if;
   end Classify_Word;

   procedure Append_Token
     (Stream : in out Token_Stream;
      Tok    : Token;
      OK     : out Boolean)
   with
     Post =>
       (if OK then
          Stream.Count = Stream.Count'Old + 1
          and then Stream.Tokens (Stream.Count - 1) = Tok
        else
          Stream.Count = Stream.Count'Old)
   is
   begin
      if Stream.Count = Max_Tokens then
         OK := False;
         return;
      end if;
      Stream.Tokens (Stream.Count) := Tok;
      Stream.Count := Stream.Count + 1;
      OK := True;
   end Append_Token;

   procedure Parse_Int_Literal
     (Src  : String;
      Pos  : in out Integer;
      Val  : out U32;
      OK   : out Boolean)
   with
     Pre  => Src'Length <= 65_536
       and then Src'Last < Integer'Last
       and then Pos in Src'Range
       and then Is_Digit (Src (Pos)),
     Post => Pos >= Pos'Old and then Pos <= Src'Last + 1
   is
      Acc  : U32 := 0;
      Base : U32;
      D    : Integer;
   begin
      Val := 0;
      OK  := False;

      --  Parse leading decimal value (either full literal or base before '#').
      while Pos <= Src'Last and then (Is_Digit (Src (Pos)) or else Src (Pos) = '_') loop
         pragma Loop_Invariant (Pos >= Pos'Loop_Entry and then Pos <= Src'Last);
         pragma Loop_Variant (Increases => Pos);
         if Src (Pos) /= '_' then
            D := Digit_Value (Src (Pos));
            if D < 0 or else D >= 10 then
               return;
            end if;
            if Acc > (U32'Last - U32 (D)) / 10 then
               return;
            end if;
            Acc := Acc * 10 + U32 (D);
         end if;
         Pos := Pos + 1;
      end loop;

      --  Optional based literal: base#digits#
      if Pos <= Src'Last and then Src (Pos) = '#' then
         if Acc < 2 or else Acc > 16 then
            return;
         end if;
         Base := Acc;
         Acc  := 0;
         Pos  := Pos + 1;
         declare
            Has_Digit : Boolean := False;
         begin
            while Pos <= Src'Last and then Src (Pos) /= '#' loop
               pragma Loop_Invariant (Pos >= Pos'Loop_Entry and then Pos <= Src'Last);
               pragma Loop_Variant (Increases => Pos);
               if Src (Pos) /= '_' then
                  D := Digit_Value (Src (Pos));
                  if D < 0 or else U32 (D) >= Base then
                     return;
                  end if;
                  if Acc > (U32'Last - U32 (D)) / Base then
                     return;
                  end if;
                  Acc := Acc * Base + U32 (D);
                  Has_Digit := True;
               end if;
               Pos := Pos + 1;
            end loop;
            if not Has_Digit or else Pos > Src'Last or else Src (Pos) /= '#' then
               return;
            end if;
            Pos := Pos + 1;
         end;
      end if;

      Val := Acc;
      OK  := True;
   end Parse_Int_Literal;

   procedure Tokenize
     (Src      : String;
      Stream   : out Token_Stream;
      Status   : out Lex_Status;
      Err_Line : out Positive;
      Err_Col  : out Positive)
   is
      Pos  : Integer := Src'First;
      Line : Positive := 1;
      Col  : Positive := 1;
      OK   : Boolean;
   begin
      Stream   := (Count => 0, Tokens => (others => <>));
      Status   := Lex_OK;
      Err_Line := 1;
      Err_Col  := 1;

      while Pos <= Src'Last loop
         pragma Loop_Invariant (Pos >= Src'First and then Pos <= Src'Last);
         pragma Loop_Variant (Increases => Pos);

         declare
            C : constant Character := Src (Pos);
         begin
            if C = ' ' or else C = ASCII.HT or else C = ASCII.CR then
               Pos := Pos + 1;
               Bump_Col (Col);

            elsif C = ASCII.LF then
               if Line < Positive'Last then
                  Line := Line + 1;
               end if;
               Col := 1;
               Pos := Pos + 1;

            elsif C = '-' and then Pos < Src'Last and then Src (Pos + 1) = '-' then
               --  Line comment
               Pos := Pos + 2;
               Bump_Col (Col);
               Bump_Col (Col);
               while Pos <= Src'Last and then Src (Pos) /= ASCII.LF loop
                  pragma Loop_Invariant (Pos >= Pos'Loop_Entry and then Pos <= Src'Last);
                  pragma Loop_Variant (Increases => Pos);
                  Pos := Pos + 1;
                  Bump_Col (Col);
               end loop;

            elsif C = '"' then
               declare
                  Lit  : Ident_Name := Empty_Ident;
                  Start_Line : constant Positive := Line;
                  Start_Col  : constant Positive := Col;
                  Closed : Boolean := False;
               begin
                  Pos := Pos + 1;
                  Bump_Col (Col);
                  while Pos <= Src'Last loop
                     pragma Loop_Invariant (Pos >= Pos'Loop_Entry and then Pos <= Src'Last);
                     pragma Loop_Variant (Increases => Pos);
                     if Src (Pos) = '"' then
                        if Pos < Src'Last and then Src (Pos + 1) = '"' then
                           if Lit.Len = Max_Ident_Len then
                              Status   := Lex_String_Too_Long;
                              Err_Line := Start_Line;
                              Err_Col  := Start_Col;
                              return;
                           end if;
                           Lit.Len := Lit.Len + 1;
                           Lit.Text (Lit.Len) := '"';
                           Pos := Pos + 2;
                           Bump_Col (Col);
                           Bump_Col (Col);
                        else
                           Pos := Pos + 1;
                           Bump_Col (Col);
                           Closed := True;
                           exit;
                        end if;
                     elsif Src (Pos) = ASCII.LF then
                        Status   := Lex_Unterminated_String;
                        Err_Line := Start_Line;
                        Err_Col  := Start_Col;
                        return;
                     else
                        if Lit.Len = Max_Ident_Len then
                           Status   := Lex_String_Too_Long;
                           Err_Line := Start_Line;
                           Err_Col  := Start_Col;
                           return;
                        end if;
                        Lit.Len := Lit.Len + 1;
                        Lit.Text (Lit.Len) := Src (Pos);
                        Pos := Pos + 1;
                        Bump_Col (Col);
                     end if;
                  end loop;
                  if not Closed then
                     Status   := Lex_Unterminated_String;
                     Err_Line := Start_Line;
                     Err_Col  := Start_Col;
                     return;
                  end if;
                  Append_Token
                    (Stream,
                     (Kind => Tok_String_Lit, Ident => Lit, Int_Val => 0,
                      Line => Start_Line, Column => Start_Col),
                     OK);
                  if not OK then
                     Status   := Lex_Too_Many_Tokens;
                     Err_Line := Line;
                     Err_Col  := Col;
                     return;
                  end if;
               end;

            elsif Is_Alpha (C) then
               declare
                  Name : Ident_Name := Empty_Ident;
                  Start_Line : constant Positive := Line;
                  Start_Col  : constant Positive := Col;
               begin
                  Name.Len := 1;
                  Name.Text (1) := To_Upper (C);
                  Pos := Pos + 1;
                  Bump_Col (Col);
                  while Pos <= Src'Last and then Is_Ident_Char (Src (Pos)) loop
                     pragma Loop_Invariant (Pos >= Pos'Loop_Entry and then Pos <= Src'Last);
                     pragma Loop_Variant (Increases => Pos);
                     if Name.Len = Max_Ident_Len then
                        Status   := Lex_Ident_Too_Long;
                        Err_Line := Start_Line;
                        Err_Col  := Start_Col;
                        return;
                     end if;
                     Name.Len := Name.Len + 1;
                     Name.Text (Name.Len) := To_Upper (Src (Pos));
                     Pos := Pos + 1;
                     Bump_Col (Col);
                  end loop;
                  declare
                     K : constant Token_Kind := Classify_Word (Name);
                  begin
                     Append_Token
                       (Stream,
                        (Kind => K, Ident => Name, Int_Val => 0,
                         Line => Start_Line, Column => Start_Col),
                        OK);
                     if not OK then
                        Status   := Lex_Too_Many_Tokens;
                        Err_Line := Start_Line;
                        Err_Col  := Start_Col;
                        return;
                     end if;
                  end;
               end;

            elsif Is_Digit (C) then
               declare
                  V       : U32;
                  Old_Pos : constant Integer := Pos;
                  Start_Line : constant Positive := Line;
                  Start_Col  : constant Positive := Col;
               begin
                  Parse_Int_Literal (Src, Pos, V, OK);
                  if not OK or else Pos <= Old_Pos then
                     Status   := Lex_Bad_Int_Literal;
                     Err_Line := Start_Line;
                     Err_Col  := Start_Col;
                     return;
                  end if;
                  if Pos - Old_Pos > Natural (Positive'Last - Col) then
                     Col := Positive'Last;
                  else
                     Col := Col + Positive (Pos - Old_Pos);
                  end if;
                  Append_Token
                    (Stream,
                     (Kind => Tok_Int_Lit, Ident => Empty_Ident, Int_Val => V,
                      Line => Start_Line, Column => Start_Col),
                     OK);
                  if not OK then
                     Status   := Lex_Too_Many_Tokens;
                     Err_Line := Start_Line;
                     Err_Col  := Start_Col;
                     return;
                  end if;
               end;

            else
               declare
                  K    : Token_Kind;
                  Step : Positive   := 1;
                  Start_Line : constant Positive := Line;
                  Start_Col  : constant Positive := Col;
               begin
                  if C = ':' and then Pos < Src'Last and then Src (Pos + 1) = '=' then
                     K := Tok_Assign; Step := 2;
                  elsif C = '=' and then Pos < Src'Last and then Src (Pos + 1) = '>' then
                     K := Tok_Arrow; Step := 2;
                  elsif C = '/' and then Pos < Src'Last and then Src (Pos + 1) = '=' then
                     K := Tok_Ne; Step := 2;
                  elsif C = '<' and then Pos < Src'Last and then Src (Pos + 1) = '=' then
                     K := Tok_Le; Step := 2;
                  elsif C = '>' and then Pos < Src'Last and then Src (Pos + 1) = '=' then
                     K := Tok_Ge; Step := 2;
                  elsif C = '.' and then Pos < Src'Last and then Src (Pos + 1) = '.' then
                     K := Tok_DotDot; Step := 2;
                  elsif C = '*' and then Pos < Src'Last and then Src (Pos + 1) = '*' then
                     K := Tok_StarStar; Step := 2;
                  else
                     case C is
                        when '+' => K := Tok_Plus;
                        when '-' => K := Tok_Minus;
                        when '*' => K := Tok_Star;
                        when '/' => K := Tok_Slash;
                        when '=' => K := Tok_Eq;
                        when '<' => K := Tok_Lt;
                        when '>' => K := Tok_Gt;
                        when '(' => K := Tok_LParen;
                        when ')' => K := Tok_RParen;
                        when ',' => K := Tok_Comma;
                        when ';' => K := Tok_Semi;
                        when ':' => K := Tok_Colon;
                        when ''' => K := Tok_Tick;
                        when '.' => K := Tok_Dot;
                        when '|' => K := Tok_Bar;
                        when others =>
                           Status   := Lex_Unexpected_Char;
                           Err_Line := Start_Line;
                           Err_Col  := Start_Col;
                           return;
                     end case;
                  end if;
                  Pos := Pos + Step;
                  for S in 1 .. Step loop
                     pragma Loop_Invariant (S <= Step);
                     Bump_Col (Col);
                  end loop;
                  Append_Token
                    (Stream,
                     (Kind => K, Ident => Empty_Ident, Int_Val => 0,
                      Line => Start_Line, Column => Start_Col),
                     OK);
                  if not OK then
                     Status   := Lex_Too_Many_Tokens;
                     Err_Line := Start_Line;
                     Err_Col  := Start_Col;
                     return;
                  end if;
               end;
            end if;
         end;
      end loop;

      Append_Token
        (Stream,
         (Kind => Tok_EOF, Ident => Empty_Ident, Int_Val => 0,
          Line => Line, Column => Col),
         OK);
      if not OK then
         Status   := Lex_Too_Many_Tokens;
         Err_Line := Line;
         Err_Col  := Col;
         return;
      end if;
   end Tokenize;

end Rujitsu_Front_Lex;
