package body Rujitsu_Obj with SPARK_Mode is

   Hex_Digits : constant String := "0123456789ABCDEF";

   function Parse_Profile (S : String) return Profile_Kind is
   begin
      if S = "d800-tx19a" then
         return Profile_D800_TX19A;
      elsif S = "generic-tx19a" then
         return Profile_Generic_TX19A;
      elsif S = "d800-fr80" then
         return Profile_D800_FR80;
      elsif S = "generic-fr80" then
         return Profile_Generic_FR80;
      else
         return Profile_None;
      end if;
   end Parse_Profile;

   function Parse_Target (S : String) return Target_Kind is
   begin
      if S = "tx19a" then
         return Target_TX19A;
      elsif S = "fr80" then
         return Target_FR80;
      else
         return Target_None;
      end if;
   end Parse_Target;

   procedure Append_Char
     (Text   : in out Obj_Text;
      C      : Character;
      OK     : in out Boolean)
   with
     Global => null,
     Post   =>
       (if OK then
          Text.Len = Text.Len'Old + 1
          and then Text.Data (Text.Len) = C
        else Text.Len = Text.Len'Old)
   is
   begin
      if not OK then
         return;
      end if;
      if Text.Len = Max_Obj_Chars then
         OK := False;
         return;
      end if;
      Text.Len := Text.Len + 1;
      Text.Data (Text.Len) := C;
   end Append_Char;

   procedure Append_Str
     (Text : in out Obj_Text;
      S    : String;
      OK   : in out Boolean)
   with
     Global => null,
     Pre    => S'First >= 1 and then S'Last <= Max_Obj_Chars,
     Post   => (if OK then Text.Len = Text.Len'Old + S'Length)
   is
      Start_Len : constant Obj_Char_Len := Text.Len;
   begin
      if not OK then
         return;
      end if;
      for I in S'Range loop
         pragma Loop_Invariant (OK);
         pragma Loop_Invariant (Text.Len = Start_Len + (I - S'First));
         pragma Loop_Variant (Increases => I);
         Append_Char (Text, S (I), OK);
         exit when not OK;
      end loop;
   end Append_Str;

   procedure Append_Hex
     (Text : in out Obj_Text;
      Val  : Natural;
      OK   : in out Boolean)
   with Global => null
   is
      V       : Natural := Val;
      Hex_Buf : String (1 .. 8);
   begin
      for I in reverse 1 .. 8 loop
         pragma Loop_Invariant (V <= Val);
         pragma Loop_Variant (Decreases => I);
         Hex_Buf (I) := Hex_Digits (V mod 16 + 1);
         V := V / 16;
      end loop;
      Append_Str (Text, "0x", OK);
      if not OK then
         return;
      end if;
      Append_Str (Text, Hex_Buf, OK);
   end Append_Hex;

   procedure Append_Name
     (Text : in out Obj_Text;
      Name : Ident_Name;
      OK   : in out Boolean)
   with Global => null
   is
   begin
      for I in 1 .. Name.Len loop
         pragma Loop_Invariant (Text.Len <= Max_Obj_Chars);
         pragma Loop_Variant (Increases => I);
         if Name.Text (I) = ' ' or else Name.Text (I) = ASCII.LF
           or else Name.Text (I) = ASCII.CR
         then
            Append_Char (Text, '_', OK);
         else
            Append_Char (Text, Name.Text (I), OK);
         end if;
         exit when not OK;
      end loop;
   end Append_Name;

   procedure Encode
     (Image  : Obj_Image;
      Text   : out Obj_Text;
      Status : out Obj_Status)
   is
      OK : Boolean := True;
   begin
      Text   := (others => <>);
      Status := Obj_OK;

      Append_Str (Text, "RUJITSU-OBJ 1" & ASCII.LF, OK);
      Append_Str (Text, "PROFILE ", OK);
      Append_Str (Text, Profile_Text (Image.Profile), OK);
      Append_Char (Text, ASCII.LF, OK);

      Append_Str (Text, "ENTRY ", OK);
      if Image.Has_Entry then
         Append_Name (Text, Image.Entry_Name, OK);
      else
         Append_Char (Text, '-', OK);
      end if;
      Append_Char (Text, ASCII.LF, OK);

      Append_Str (Text, "IR_FUNCS ", OK);
      Append_Hex (Text, Image.IR_Func_Count, OK);
      Append_Char (Text, ASCII.LF, OK);
      Append_Str (Text, "IR_GLOBALS ", OK);
      Append_Hex (Text, Image.IR_Global_Count, OK);
      Append_Char (Text, ASCII.LF, OK);
      Append_Str (Text, "IR_INIT ", OK);
      Append_Hex (Text, Image.IR_Init_Len, OK);
      Append_Char (Text, ASCII.LF, OK);
      Append_Str (Text, "IR_VALID ", OK);
      Append_Char (Text, (if Image.IR_Valid then '1' else '0'), OK);
      Append_Char (Text, ASCII.LF, OK);

      Append_Str (Text, "PACKAGES ", OK);
      Append_Hex (Text, Image.Package_Count, OK);
      Append_Char (Text, ASCII.LF, OK);

      for P in 0 .. Max_Obj_Packages - 1 loop
         exit when P >= Image.Package_Count;
         pragma Loop_Invariant (Text.Len <= Max_Obj_Chars);
         pragma Loop_Invariant (P <= Image.Package_Count);
         Append_Str (Text, "PACKAGE" & ASCII.LF, OK);
         Append_Str (Text, "NAME ", OK);
         Append_Name (Text, Image.Packages (P).Name, OK);
         Append_Char (Text, ASCII.LF, OK);

         Append_Str (Text, "SPEC_LEN ", OK);
         Append_Hex (Text, Image.Packages (P).Spec.Len, OK);
         Append_Char (Text, ASCII.LF, OK);
         Append_Str (Text, "SPEC" & ASCII.LF, OK);
         for I in 1 .. Image.Packages (P).Spec.Len loop
            pragma Loop_Invariant (Text.Len <= Max_Obj_Chars);
            pragma Loop_Variant (Increases => I);
            Append_Char (Text, Image.Packages (P).Spec.Text (I), OK);
            exit when not OK;
         end loop;
         Append_Char (Text, ASCII.LF, OK);

         Append_Str (Text, "BODY_LEN ", OK);
         Append_Hex (Text, Image.Packages (P).Body_Src.Len, OK);
         Append_Char (Text, ASCII.LF, OK);
         Append_Str (Text, "BODY" & ASCII.LF, OK);
         for I in 1 .. Image.Packages (P).Body_Src.Len loop
            pragma Loop_Invariant (Text.Len <= Max_Obj_Chars);
            pragma Loop_Variant (Increases => I);
            Append_Char (Text, Image.Packages (P).Body_Src.Text (I), OK);
            exit when not OK;
         end loop;
         Append_Char (Text, ASCII.LF, OK);

         Append_Str (Text, "PACKAGE_END" & ASCII.LF, OK);
         exit when not OK;
      end loop;

      Append_Str (Text, "SYMBOLS ", OK);
      Append_Hex (Text, Image.Symbol_Count, OK);
      Append_Char (Text, ASCII.LF, OK);
      for S in 0 .. Max_Obj_Symbols - 1 loop
         exit when S >= Image.Symbol_Count;
         pragma Loop_Invariant (Text.Len <= Max_Obj_Chars);
         pragma Loop_Invariant (S <= Image.Symbol_Count);
         Append_Str (Text, "SYMBOL ", OK);
         Append_Name (Text, Image.Symbols (S).Name, OK);
         Append_Char (Text, ' ', OK);
         Append_Hex (Text, Image.Symbols (S).Index, OK);
         Append_Char (Text, ' ', OK);
         Append_Char (Text, (if Image.Symbols (S).Is_Defined then '1' else '0'), OK);
         Append_Char (Text, ASCII.LF, OK);
         exit when not OK;
      end loop;

      Append_Str (Text, "END" & ASCII.LF, OK);
      if not OK then
         Status := Obj_Too_Large;
      end if;
   end Encode;

   procedure Decode
     (Text   : String;
      Image  : out Obj_Image;
      Status : out Obj_Status)
   is
      Pos : Integer := Text'First;

      procedure Next_Line (First, Last : out Integer; Found : out Boolean)
      with
        Pre  =>
          Text'First = 1
          and then Text'Last in 0 .. Max_Obj_Chars
          and then Pos in 1 .. Text'Last + 1,
        Post =>
          Pos in 1 .. Text'Last + 1
          and then Pos >= Pos'Old
          and then
            (if Found then
               First in 1 .. Text'Last
               and then Last in First - 1 .. Text'Last
             else First = Pos'Old and then Last = Pos'Old - 1)
      is
         Start : constant Integer := Pos;
         Idx   : Integer := Start;
      begin
         First := Start;
         Last  := Start - 1;
         Found := False;
         if Start > Text'Last then
            return;
         end if;
         while Idx <= Text'Last and then Text (Idx) /= ASCII.LF loop
            pragma Loop_Invariant (Idx >= Start and then Idx <= Text'Last);
            pragma Loop_Variant (Increases => Idx);
            Idx := Idx + 1;
         end loop;
         if Idx <= Text'Last then
            Last := Idx - 1;
            Pos  := Idx + 1;
         else
            Last := Text'Last;
            Pos  := Text'Last + 1;
         end if;
         if Last >= First and then Text (Last) = ASCII.CR then
            Last := Last - 1;
         end if;
         Found := True;
      end Next_Line;

      function Line_Is (First, Last : Integer; S : String) return Boolean
      with
        Pre =>
          Text'First = 1
          and then Text'Last in 0 .. Max_Obj_Chars
          and then First in 1 .. Text'Last
          and then Last in First - 1 .. Text'Last
          and then S'First >= 1
          and then S'Last <= Max_Obj_Chars
      is
      begin
         if Last < First or else Last - First + 1 /= S'Length then
            return False;
         end if;
         for I in 0 .. S'Length - 1 loop
            pragma Loop_Invariant (I <= S'Length);
            pragma Loop_Variant (Increases => I);
            if Text (First + I) /= S (S'First + I) then
               return False;
            end if;
         end loop;
         return True;
      end Line_Is;

      function Line_Starts (First, Last : Integer; S : String) return Boolean
      with
        Pre =>
          Text'First = 1
          and then Text'Last in 0 .. Max_Obj_Chars
          and then First in 1 .. Text'Last
          and then Last in First - 1 .. Text'Last
          and then S'First >= 1
          and then S'Last <= Max_Obj_Chars
      is
      begin
         if Last < First or else Last - First + 1 < S'Length then
            return False;
         end if;
         for I in 0 .. S'Length - 1 loop
            pragma Loop_Invariant (I <= S'Length);
            pragma Loop_Variant (Increases => I);
            if Text (First + I) /= S (S'First + I) then
               return False;
            end if;
         end loop;
         return True;
      end Line_Starts;

      procedure Line_Value
        (First, Last : Integer; Prefix : String; Val : out Natural; OK : out Boolean)
      with
        Pre =>
          Text'First = 1
          and then Text'Last in 0 .. Max_Obj_Chars
          and then First in 1 .. Text'Last
          and then Last in First - 1 .. Text'Last
          and then Prefix'First >= 1
          and then Prefix'Last <= 64
      is
         Base : constant Integer := First + Prefix'Length + 1;
         Start : Integer := Base;
         Acc  : Natural := 0;
         Any  : Boolean := False;
      begin
         Val := 0;
         OK  := False;
         if not Line_Starts (First, Last, Prefix)
           or else Last < Base
           or else Text (First + Prefix'Length) /= ' '
         then
            return;
         end if;
         if Base < Last and then Text (Base) = '0'
           and then (Text (Base + 1) = 'x' or else Text (Base + 1) = 'X')
         then
            Start := Base + 2;
         end if;
         if Start > Last then
            return;
         end if;
         for I in Start .. Last loop
            pragma Loop_Invariant (I <= Last + 1);
            pragma Loop_Variant (Increases => I);
            declare
               C : constant Character := Text (I);
               D : Natural;
            begin
               if C in '0' .. '9' then
                  D := Character'Pos (C) - Character'Pos ('0');
               elsif C in 'A' .. 'F' then
                  D := 10 + Character'Pos (C) - Character'Pos ('A');
               elsif C in 'a' .. 'f' then
                  D := 10 + Character'Pos (C) - Character'Pos ('a');
               else
                  return;
               end if;
               if Acc > (Natural'Last - D) / 16 then
                  return;
               end if;
               Acc := Acc * 16 + D;
               Any := True;
            end;
         end loop;
         if not Any then
            return;
         end if;
         Val := Acc;
         OK  := True;
      end Line_Value;

      procedure Line_Name
        (First, Last : Integer; Prefix : String; Name : out Ident_Name; OK : out Boolean)
      with
        Pre =>
          Text'First = 1
          and then Text'Last in 0 .. Max_Obj_Chars
          and then First in 1 .. Text'Last
          and then Last in First - 1 .. Text'Last
          and then Prefix'First >= 1
          and then Prefix'Last <= 64
      is
         Base : constant Integer := First + Prefix'Length + 1;
      begin
         Name := Empty_Ident;
         OK   := False;
         if not Line_Starts (First, Last, Prefix)
           or else Last < Base
           or else Text (First + Prefix'Length) /= ' '
         then
            return;
         end if;
         if Last - Base + 1 > Max_Ident_Len then
            return;
         end if;
         Name.Len := Last - Base + 1;
         for I in Base .. Last loop
            pragma Loop_Invariant (I <= Last + 1);
            pragma Loop_Variant (Increases => I);
            Name.Text (I - Base + 1) := Text (I);
         end loop;
         OK := True;
      end Line_Name;

      function Line_Rest_Is (First, Last : Integer; Prefix, S : String) return Boolean
      with
        Pre =>
          Text'First = 1
          and then Text'Last in 0 .. Max_Obj_Chars
          and then First in 1 .. Text'Last
          and then Last in First - 1 .. Text'Last
          and then Prefix'First >= 1
          and then Prefix'Last <= 64
          and then S'First >= 1
          and then S'Last <= 64
      is
         Base : constant Integer := First + Prefix'Length + 1;
      begin
         if not Line_Starts (First, Last, Prefix)
           or else Last < Base
           or else Text (First + Prefix'Length) /= ' '
           or else Last - Base + 1 /= S'Length
         then
            return False;
         end if;
         for I in 0 .. S'Length - 1 loop
            pragma Loop_Invariant (I <= S'Length);
            pragma Loop_Variant (Increases => I);
            if Text (Base + I) /= S (S'First + I) then
               return False;
            end if;
         end loop;
         return True;
      end Line_Rest_Is;

      F, L : Integer;
      Line_OK : Boolean;
      Val  : Natural;
      Name : Ident_Name;
      Spec_Len, Body_Len : Natural;
      Pkg : Obj_Package;
   begin
      Image  := (others => <>);
      Status := Obj_OK;

      Next_Line (F, L, Line_OK);
      if not Line_OK or else not Line_Is (F, L, "RUJITSU-OBJ 1") then
         Status := Obj_Bad_Header;
         return;
      end if;

      Next_Line (F, L, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      if Line_Rest_Is (F, L, "PROFILE", "d800-tx19a") then
         Image.Profile := Profile_D800_TX19A;
      elsif Line_Rest_Is (F, L, "PROFILE", "generic-tx19a") then
         Image.Profile := Profile_Generic_TX19A;
      elsif Line_Rest_Is (F, L, "PROFILE", "d800-fr80") then
         Image.Profile := Profile_D800_FR80;
      elsif Line_Rest_Is (F, L, "PROFILE", "generic-fr80") then
         Image.Profile := Profile_Generic_FR80;
      else
         Status := Obj_Bad_Profile;
         return;
      end if;

      Next_Line (F, L, Line_OK);
      if not Line_OK or else not Line_Starts (F, L, "ENTRY ") then
         Status := Obj_Bad_Header;
         return;
      end if;
      if Line_Is (F, L, "ENTRY -") then
         Image.Has_Entry := False;
      else
         Line_Name (F, L, "ENTRY", Name, Line_OK);
         if not Line_OK then
            Status := Obj_Bad_Header;
            return;
         end if;
         Image.Entry_Name := Name;
         Image.Has_Entry  := True;
      end if;

      Next_Line (F, L, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Line_Value (F, L, "IR_FUNCS", Val, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Image.IR_Func_Count := Val;
      Next_Line (F, L, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Line_Value (F, L, "IR_GLOBALS", Val, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Image.IR_Global_Count := Val;
      Next_Line (F, L, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Line_Value (F, L, "IR_INIT", Val, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Image.IR_Init_Len := Val;
      Next_Line (F, L, Line_OK);
      if not Line_OK or else L < F + 9
        or else not Line_Starts (F, L, "IR_VALID ")
      then
         Status := Obj_Bad_Header;
         return;
      end if;
      Image.IR_Valid := Text (L) = '1';

      Next_Line (F, L, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Line_Value (F, L, "PACKAGES", Val, Line_OK);
      if not Line_OK or else Val > Max_Obj_Packages then
         Status := (if Line_OK then Obj_Too_Many_Packages else Obj_Bad_Header);
         return;
      end if;
      Image.Package_Count := Val;

      for P in 0 .. Max_Obj_Packages - 1 loop
         exit when P >= Image.Package_Count;
         pragma Loop_Invariant (P <= Image.Package_Count);
         pragma Loop_Invariant (Pos in 1 .. Text'Last + 1);
         Next_Line (F, L, Line_OK);
         if not Line_OK or else not Line_Is (F, L, "PACKAGE") then
            Status := Obj_Bad_Header;
            return;
         end if;
         Next_Line (F, L, Line_OK);
         if not Line_OK then
            Status := Obj_Bad_Header;
            return;
         end if;
         Line_Name (F, L, "NAME", Name, Line_OK);
         if not Line_OK then
            Status := Obj_Bad_Header;
            return;
         end if;
         Pkg := (others => <>);
         Pkg.Name := Name;

         Next_Line (F, L, Line_OK);
         if not Line_OK then
            Status := Obj_Bad_Header;
            return;
         end if;
         Line_Value (F, L, "SPEC_LEN", Val, Line_OK);
         if not Line_OK or else Val > Max_Obj_Source then
            Status := Obj_Bad_Source;
            return;
         end if;
         Spec_Len := Val;
         Next_Line (F, L, Line_OK);
         if not Line_OK or else not Line_Is (F, L, "SPEC") then
            Status := Obj_Bad_Header;
            return;
         end if;
         if Pos > Text'Last or else Spec_Len > Text'Last - Pos + 1 then
            Status := Obj_Bad_Source;
            return;
         end if;
         for I in 1 .. Spec_Len loop
            pragma Loop_Invariant (I <= Spec_Len + 1);
            pragma Loop_Variant (Increases => I);
            Pkg.Spec.Text (I) := Text (Pos + I - 1);
         end loop;
         Pkg.Spec.Len := Spec_Len;
         Pkg.Has_Spec := Spec_Len > 0;
         Pos := Pos + Spec_Len;
         if Pos > Text'Last or else Text (Pos) /= ASCII.LF then
            Status := Obj_Bad_Source;
            return;
         end if;
         Pos := Pos + 1;

         Next_Line (F, L, Line_OK);
         if not Line_OK then
            Status := Obj_Bad_Header;
            return;
         end if;
         Line_Value (F, L, "BODY_LEN", Val, Line_OK);
         if not Line_OK or else Val > Max_Obj_Source then
            Status := Obj_Bad_Source;
            return;
         end if;
         Body_Len := Val;
         Next_Line (F, L, Line_OK);
         if not Line_OK or else not Line_Is (F, L, "BODY") then
            Status := Obj_Bad_Header;
            return;
         end if;
         if Pos > Text'Last or else Body_Len > Text'Last - Pos + 1 then
            Status := Obj_Bad_Source;
            return;
         end if;
         for I in 1 .. Body_Len loop
            pragma Loop_Invariant (I <= Body_Len + 1);
            pragma Loop_Variant (Increases => I);
            Pkg.Body_Src.Text (I) := Text (Pos + I - 1);
         end loop;
         Pkg.Body_Src.Len := Body_Len;
         Pkg.Has_Body     := Body_Len > 0;
         Pos := Pos + Body_Len;
         if Pos > Text'Last or else Text (Pos) /= ASCII.LF then
            Status := Obj_Bad_Source;
            return;
         end if;
         Pos := Pos + 1;

         Next_Line (F, L, Line_OK);
         if not Line_OK or else not Line_Is (F, L, "PACKAGE_END") then
            Status := Obj_Bad_Header;
            return;
         end if;
         Image.Packages (P) := Pkg;
      end loop;

      Next_Line (F, L, Line_OK);
      if not Line_OK then
         Status := Obj_Bad_Header;
         return;
      end if;
      Line_Value (F, L, "SYMBOLS", Val, Line_OK);
      if not Line_OK or else Val > Max_Obj_Symbols then
         Status := (if Line_OK then Obj_Too_Many_Symbols else Obj_Bad_Header);
         return;
      end if;
      Image.Symbol_Count := Val;

      for S in 0 .. Max_Obj_Symbols - 1 loop
         exit when S >= Image.Symbol_Count;
         pragma Loop_Invariant (S <= Image.Symbol_Count);
         pragma Loop_Invariant (Pos in 1 .. Text'Last + 1);
         Next_Line (F, L, Line_OK);
         if not Line_OK or else not Line_Starts (F, L, "SYMBOL ") then
            Status := Obj_Bad_Header;
            return;
         end if;
         declare
            Base : constant Integer := F + 7;
            Sp   : Integer := Base;
         begin
            while Sp <= L and then Text (Sp) /= ' ' loop
               pragma Loop_Invariant (Sp >= Base and then Sp <= L + 1);
               pragma Loop_Variant (Increases => Sp);
               Sp := Sp + 1;
            end loop;
            if Sp = Base or else Sp > L or else Sp - Base > Max_Ident_Len then
               Status := Obj_Bad_Header;
               return;
            end if;
            Name := Empty_Ident;
            Name.Len := Sp - Base;
            for I in 0 .. Name.Len - 1 loop
               pragma Loop_Invariant (I <= Name.Len);
               pragma Loop_Variant (Increases => I);
               Name.Text (I + 1) := Text (Base + I);
            end loop;
            Image.Symbols (S).Name := Name;
            declare
               Idx_Start : Integer := Sp + 1;
               Idx_End   : Integer := Idx_Start;
               Acc       : Natural := 0;
               Any       : Boolean := False;
            begin
               if Idx_Start < L and then Text (Idx_Start) = '0'
                 and then (Text (Idx_Start + 1) = 'x' or else Text (Idx_Start + 1) = 'X')
               then
                  Idx_Start := Idx_Start + 2;
                  Idx_End   := Idx_Start;
               end if;
               while Idx_End <= L and then Text (Idx_End) /= ' ' loop
                  pragma Loop_Invariant (Idx_End >= Idx_Start and then Idx_End <= L + 1);
                  pragma Loop_Variant (Increases => Idx_End);
                  Idx_End := Idx_End + 1;
               end loop;
               if Idx_End = Idx_Start then
                  Status := Obj_Bad_Header;
                  return;
               end if;
               for I in Idx_Start .. Idx_End - 1 loop
                  pragma Loop_Invariant (I <= Idx_End);
                  pragma Loop_Variant (Increases => I);
                  declare
                     C : constant Character := Text (I);
                     D : Natural;
                  begin
                     if C in '0' .. '9' then
                        D := Character'Pos (C) - Character'Pos ('0');
                     elsif C in 'A' .. 'F' then
                        D := 10 + Character'Pos (C) - Character'Pos ('A');
                     elsif C in 'a' .. 'f' then
                        D := 10 + Character'Pos (C) - Character'Pos ('a');
                     else
                        Status := Obj_Bad_Header;
                        return;
                     end if;
                     if Acc > (Natural'Last - D) / 16 then
                        Status := Obj_Bad_Number;
                        return;
                     end if;
                     Acc := Acc * 16 + D;
                     Any := True;
                  end;
               end loop;
               if not Any then
                  Status := Obj_Bad_Header;
                  return;
               end if;
               Image.Symbols (S).Index := Acc;
               Image.Symbols (S).Is_Defined :=
                 Idx_End < L and then Text (Idx_End + 1) = '1';
            end;
         end;
      end loop;

      Next_Line (F, L, Line_OK);
      if not Line_OK or else not Line_Is (F, L, "END") then
         Status := Obj_Bad_Trailer;
         return;
      end if;
      --  A valid container ends exactly after the END record; trailing bytes
      --  indicate truncation, concatenation or corruption of the frame.
      if Pos /= Text'Last + 1 then
         Status := Obj_Bad_Trailer;
         return;
      end if;
   end Decode;

end Rujitsu_Obj;
