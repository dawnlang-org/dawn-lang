cuda_tile.module @m {
  entry @n20_bf16_pers_sm100(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>) optimization_hints=<sm_100 = {num_cta_in_cga = 2, occupancy = 1}> {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %3 = offset %2, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %4 = make_tensor_view %3, shape = [2048, 2048], strides = [2048, 1] : tensor_view<2048x2048xbf16, strides=[2048, 1]>
    %5 = make_partition_view %4 : partition_view<tile=(256x256), tensor_view<2048x2048xbf16, strides=[2048, 1]>, dim_map=[0, 1]>
    %6, %7, %8 = get_tile_block_id : tile<i32>
    %9 = constant <i32: 64> : tile<i32>
    %10, %11, %12 = get_num_tile_blocks : tile<i32>
    %13 = for %14 in (%6 to %9, step %10) : tile<i32> iter_values(%15 = %0) -> (token) {
      %16 = constant <i32: 64> : tile<i32>
      %17 = divi %14, %16 signed : tile<i32>
      %18 = constant <i32: 8> : tile<i32>
      %19 = muli %17, %18 : tile<i32>
      %20 = remi %14, %16 signed : tile<i32>
      %21 = constant <i32: 8> : tile<i32>
      %22 = remi %20, %21 signed : tile<i32>
      %23 = addi %19, %22 : tile<i32>
      %24 = divi %20, %21 signed : tile<i32>
      %25 = constant <f32: 0.0> : tile<256x256xf32>
      %26 = constant <i32: 0> : tile<i32>
      %27 = constant <i32: 8> : tile<i32>
      %28 = constant <i32: 1> : tile<i32>
      %29 = for %30 in (%26 to %27, step %28) : tile<i32> iter_values(%31 = %25) -> (tile<256x256xf32>) {
        %32 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
        %33 = make_tensor_view %32, shape = [2048, 512], strides = [512, 1] : tensor_view<2048x512xbf16, strides=[512, 1]>
        %34 = make_partition_view %33 : partition_view<tile=(256x64), padding_value = zero, tensor_view<2048x512xbf16, strides=[512, 1]>, dim_map=[0, 1]>
        %35, %36 = load_view_tko weak %34[%23, %30] token=%0 : partition_view<tile=(256x64), padding_value = zero, tensor_view<2048x512xbf16, strides=[512, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<256x64xbf16>, token
        %37 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
        %38 = make_tensor_view %37, shape = [512, 2048], strides = [2048, 1] : tensor_view<512x2048xbf16, strides=[2048, 1]>
        %39 = make_partition_view %38 : partition_view<tile=(64x256), padding_value = zero, tensor_view<512x2048xbf16, strides=[2048, 1]>, dim_map=[0, 1]>
        %40, %41 = load_view_tko weak %39[%30, %24] token=%0 : partition_view<tile=(64x256), padding_value = zero, tensor_view<512x2048xbf16, strides=[2048, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x256xbf16>, token
        %42 = mmaf %35, %40, %31 : tile<256x64xbf16>, tile<64x256xbf16>, tile<256x256xf32>
        continue %42 : tile<256x256xf32>
      }
      %43 = ftof %29 rounding<nearest_even> : tile<256x256xf32> -> tile<256x256xbf16>
      %44 = store_view_tko weak %43, %5[%23, %24] token=%15 : tile<256x256xbf16>, partition_view<tile=(256x256), tensor_view<2048x2048xbf16, strides=[2048, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      continue %44 : token
    }
    return
  }
}
