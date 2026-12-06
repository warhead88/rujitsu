package body Sensor_Poll with SPARK_Mode is
   procedure Read_Ready (Is_Ready : out Boolean) is
      Rdy : U1;
   begin
      --  A volatile read is a side effect: read the bit into a local first
      --  instead of using Hw.Ready directly inside a comparison.
      Rdy := Hw.Ready;
      Is_Ready := Rdy = 1;
   end Read_Ready;

   procedure Saturate (Value : in out U16) is
   begin
      if Value > 16#0FFF# then
         Value := 16#0FFF#;
      end if;
   end Saturate;

   procedure Run is
      Polls  : U32 := 0;
      Sample : U16;
      Seen   : Boolean := False;
   begin
      --  Bounded volatile poll.  Read_Ready performs the single volatile
      --  read; the loop itself only handles ordinary state.
      while Polls < Max_Polls loop
         pragma Loop_Invariant (Polls <= Max_Polls);
         pragma Loop_Variant (Increases => Polls);

         Read_Ready (Seen);
         if Seen then
            exit;
         end if;

         Polls := Polls + 1;
      end loop;

      if Seen then
         Sample := Hw.Sample;
         State.Samples := 1;
         State.Sum := U32 (Sample);
         State.Last := Sample;

         --  In out update of one field of the state struct.
         Saturate (State.Last);
         State.Errors := 0;
      else
         State.Samples := 0;
         State.Sum := 0;
         State.Last := 0;
         State.Errors := 1;
      end if;
   end Run;
end Sensor_Poll;
