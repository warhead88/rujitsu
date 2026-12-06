package body Rujitsu_Image with SPARK_Mode is

   function Align_Up4 (N : Image_Length) return Image_Length is
   begin
      if N mod 4 = 0 then
         return N;
      else
         return N + (4 - N mod 4);
      end if;
   end Align_Up4;

   procedure Compute_Layout
     (M         : IR_Module;
      Code_Base : U32;
      Code_Size : Image_Length;
      Layout    : out Image_Layout)
   is
      Rom_Off : Image_Length;
      Total   : Natural;
      Next_G  : Natural := 0;
   begin
      Layout := (OK        => False,
                 Code_Base => Code_Base,
                 Code_Size => Code_Size,
                 Init_Len  => M.Init_Len,
                 others    => <>);

      Rom_Off := Align_Up4 (Code_Size);
      Total   := Rom_Off + Natural (M.Init_Len);

      if Total > Max_Image_Bytes then
         return;
      end if;
      if Code_Base > U32'Last - U32 (Total) then
         return;
      end if;

      Layout.Init_ROM_Offset  := Rom_Off;
      Layout.Init_ROM_Addr    := Code_Base + U32 (Rom_Off);
      Layout.Total_Image_Size := Total;
      Layout.Entry_Offset     := 0;

      for G in Global_Id loop
         pragma Loop_Invariant (Next_G = G);
         pragma Loop_Invariant
           (for all K in Global_Id =>
              (if K < Next_G then
                 (if K < M.Global_Count then
                    Layout.Rom_Valid (K) = Needs_Init_Copy (M.Globals (K))
                    and then Layout.Bss_Valid (K) = Needs_Zero (M.Globals (K))
                    and then Layout.Bss_Addr (K) = M.Globals (K).Addr
                    and then
                      (if Layout.Bss_Valid (K) then
                         Layout.Bss_Size (K) = M.Globals (K).Size_Bytes)
                    and then
                      (if Layout.Rom_Valid (K) then
                         Layout.Rom_Offset (K) =
                           Rom_Off + Natural (M.Globals (K).Init_Offset))
                  else
                    Layout.Rom_Valid (K) = False
                    and then Layout.Bss_Valid (K) = False)
                 and then Layout.Rom_Offset (K) <= Total));

         if G < M.Global_Count then
            declare
               GD : Global_Desc renames M.Globals (G);
            begin
               if Needs_Init_Copy (GD) then
                  Layout.Rom_Offset (G) := Rom_Off + Natural (GD.Init_Offset);
                  Layout.Rom_Valid (G)  := True;
               end if;
               Layout.Bss_Addr (G) := GD.Addr;
               if Needs_Zero (GD) then
                  Layout.Bss_Size (G)  := GD.Size_Bytes;
                  Layout.Bss_Valid (G) := True;
               end if;
            end;
         end if;
         Next_G := G + 1;
      end loop;

      pragma Assert (Next_G >= Natural (Global_Id'Last) + 1);
      Layout.OK := True;
   end Compute_Layout;

   function Rom_Addr (L : Image_Layout; G : Global_Id) return U32 is
   begin
      return L.Code_Base + U32 (L.Rom_Offset (G));
   end Rom_Addr;

   procedure Assemble
     (M    : IR_Module;
      Code : Code_Buffer;
      L    : Image_Layout;
      Img  : out Code_Buffer)
   is
      Cur : Natural := 0;
   begin
      Img := (Data => (others => 0), Len => 0, Overflow => False);

      while Cur < Code.Len loop
         pragma Loop_Invariant
           (Cur <= Code.Len
            and then
              (for all K in Code_Index =>
                 (if K < Cur then Img.Data (K) = Code.Data (K))));
         pragma Loop_Variant (Increases => Cur);
         Img.Data (Cur) := Code.Data (Cur);
         Cur := Cur + 1;
      end loop;

      pragma Assert
        (for all K in Code_Index =>
           (if K < Code.Len then Img.Data (K) = Code.Data (K)));

      --  Pad .text to the 4-byte-aligned start of the load image.
      while Cur < L.Init_ROM_Offset loop
         pragma Loop_Invariant
           (Cur <= L.Init_ROM_Offset
            and then Cur >= Code.Len
            and then
              (for all K in Code_Index =>
                 (if K < Code.Len then Img.Data (K) = Code.Data (K)))
            and then
              (for all K in Code_Index =>
                 (if K >= Code.Len and then K < Cur then Img.Data (K) = 0)));
         pragma Loop_Variant (Increases => Cur);
         Img.Data (Cur) := 0;
         Cur := Cur + 1;
      end loop;

      pragma Assert
        (for all K in Code_Index =>
           (if K < Code.Len then Img.Data (K) = Code.Data (K)));
      pragma Assert
        (for all K in Code_Index =>
           (if K >= Code.Len and then K < L.Init_ROM_Offset
            then Img.Data (K) = 0));

      declare
         K : Natural := 0;
      begin
         while K < Natural (M.Init_Len) loop
            pragma Loop_Invariant
              (K <= Natural (M.Init_Len)
               and then
                 (for all J in Code_Index =>
                    (if J < Code.Len then Img.Data (J) = Code.Data (J)))
               and then
                 (for all J in Code_Index =>
                    (if J >= Code.Len and then J < L.Init_ROM_Offset
                     then Img.Data (J) = 0))
               and then
                 (for all J in Init_Index =>
                    (if J < K then
                       Img.Data (L.Init_ROM_Offset + J) = M.Init_Pool (J))));
            pragma Loop_Variant (Increases => K);
            Img.Data (L.Init_ROM_Offset + K) := M.Init_Pool (Init_Index (K));
            K := K + 1;
         end loop;
      end;

      Img.Len := L.Total_Image_Size;
   end Assemble;

end Rujitsu_Image;
